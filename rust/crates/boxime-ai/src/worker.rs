use crate::{AiBackend, CircuitBreaker, NeuralPrompt};
use boxime_core::{BoximeError, BoximeResult, GenerationId};
use crossbeam_channel::{Receiver, Sender, bounded};
use parking_lot::Mutex;
use std::{
    sync::Arc,
    thread,
    time::{Duration, Instant},
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum AiTaskMode {
    /// Legacy/default behavior: rescore if `candidates` is non-empty, else predict next words.
    #[default]
    Auto,
    /// Silently advance Prefix KV-Cache without producing a Frame 1 UI snapshot.
    WarmupOnly,
    /// Explicitly request idle next-word predictions (typically after a dwell timer).
    IdlePredict,
    /// Explicitly rescore composing candidates against the live Prefix KV-Cache.
    Rescore,
}

#[derive(Debug, Clone)]
pub struct AiTask {
    pub generation: GenerationId,
    pub context: String,
    pub candidates: Vec<String>,
    pub mode: AiTaskMode,
}

#[derive(Debug, Clone)]
pub struct AiResult {
    pub generation: GenerationId,
    pub rescores: Vec<f32>,
    pub predictions: Vec<String>,
    pub latency_us: u64,
    pub backend_name: String,
}

struct State {
    latest: GenerationId,
    ticket: u64,
    breaker: CircuitBreaker,
    timeout: Duration,
    started: Option<Instant>,
    clear_context: bool,
    backend: String,
    last_latency_us: Option<u64>,
}

impl State {
    // Submissions and status checks must see the timeout even when a native
    // call has not returned. Taking the start time counts each timeout once.
    fn expire(&mut self) {
        if self.started.is_some_and(|t| t.elapsed() >= self.timeout) {
            self.started = None;
            self.breaker.record_timeout();
        }
    }

    fn invalidate(&mut self) {
        self.started = None;
        self.ticket = self.ticket.wrapping_add(1);
    }
}

struct Job {
    ticket: u64,
    task: AiTask,
}

pub struct AiWorker {
    state: Arc<Mutex<State>>,
    sender: Sender<Option<Job>>,
    pending: Receiver<Option<Job>>,
    results: Receiver<(u64, AiResult)>,
}

impl AiWorker {
    pub fn spawn(backend: impl AiBackend, timeout: Duration) -> BoximeResult<Self> {
        Self::with_breaker(backend, timeout, CircuitBreaker::default())
    }

    pub fn with_breaker(
        mut backend: impl AiBackend,
        timeout: Duration,
        breaker: CircuitBreaker,
    ) -> BoximeResult<Self> {
        let (sender, pending) = bounded::<Option<Job>>(1);
        let (out, results) = bounded(1);
        let state = Arc::new(Mutex::new(State {
            latest: GenerationId(0),
            ticket: 0,
            breaker,
            timeout,
            started: None,
            clear_context: false,
            backend: backend.backend_info().name,
            last_latency_us: None,
        }));
        let queue = pending.clone();
        let shared = state.clone();
        thread::Builder::new()
            .name("boxime-ai".into())
            .spawn(move || {
                let mut previous = String::new();
                while let Ok(message) = queue.recv() {
                    // Clearing remains mandatory if rapid typing replaces the
                    // wake-up in the one-slot queue before it is consumed.
                    let clear = std::mem::take(&mut shared.lock().clear_context);
                    if clear {
                        previous.clear();
                        if backend.truncate_kv_cache(0).is_err() {
                            let mut state = shared.lock();
                            state.clear_context = true;
                            state.breaker.record_hard_error();
                            continue;
                        }
                    }
                    let Some(Job { ticket, task }) = message else {
                        continue;
                    };
                    let start = Instant::now();
                    {
                        let mut control = shared.lock();
                        if control.ticket != ticket {
                            continue;
                        }
                        control.started = Some(start);
                    }
                    let expired = || start.elapsed() >= timeout;
                    let cancelled = || expired() || shared.lock().ticket != ticket;
                    let result = infer(&mut backend, task, &mut previous, &cancelled);
                    let mut control = shared.lock();
                    if control.ticket != ticket {
                        continue;
                    }
                    control.expire();
                    let timed_out = control.started.take().is_none();
                    match result {
                        Err(e) => {
                            tracing::warn!(%e,"AI backend failure");
                            control.breaker.record_hard_error();
                        }
                        _ if timed_out => {}
                        Ok(Some(mut frame)) => {
                            control.breaker.record_success();
                            frame.latency_us = start.elapsed().as_micros() as u64;
                            control.last_latency_us = Some(frame.latency_us);
                            // submit drains previous results under this same lock.
                            let _ = out.try_send((ticket, frame));
                        }
                        Ok(None) => continue,
                    }
                    if control.breaker.is_open() {
                        drop(control);
                        // Session creation must never hold up a new submission.
                        if matches!(backend.activate_fallback(), Ok(true)) {
                            previous.clear();
                            let backend_name = backend.backend_info().name;
                            let mut control = shared.lock();
                            control.backend = backend_name;
                            control.last_latency_us = None;
                            control.breaker.reset();
                        }
                    }
                }
            })?;
        Ok(Self {
            state,
            sender,
            pending,
            results,
        })
    }

    /// A newer submission atomically evicts both queued work and unread output.
    /// A ticket also distinguishes two requests for the same generation.
    pub fn submit(&self, task: AiTask) -> bool {
        let mut state = self.state.lock();
        state.expire();
        if task.generation < state.latest || state.breaker.is_open() {
            return false;
        }
        state.latest = task.generation;
        state.invalidate();
        let _ = self.pending.try_recv();
        let _ = self.results.try_recv();
        self.sender
            .try_send(Some(Job {
                ticket: state.ticket,
                task,
            }))
            .is_ok()
    }

    pub fn reset_context(&self, generation: GenerationId) {
        let mut state = self.state.lock();
        state.latest = generation;
        state.invalidate();
        state.clear_context = true;
        state.last_latency_us = None;
        let _ = self.pending.try_recv();
        let _ = self.results.try_recv();
        let _ = self.sender.try_send(None);
    }

    pub fn diagnostics(&self) -> (String, Option<u64>, bool) {
        let mut state = self.state.lock();
        state.expire();
        (
            state.backend.clone(),
            state.last_latency_us,
            state.breaker.is_open(),
        )
    }

    pub fn cancel_before(&self, generation: GenerationId) {
        let mut state = self.state.lock();
        if generation > state.latest {
            state.latest = generation;
            state.invalidate();
            let _ = self.pending.try_recv();
            if state.clear_context {
                let _ = self.sender.try_send(None);
            }
            let _ = self.results.try_recv();
        }
    }

    pub fn try_recv(&self) -> Option<AiResult> {
        let (ticket, frame) = self.results.try_recv().ok()?;
        (self.state.lock().ticket == ticket).then_some(frame)
    }

    pub fn recv_timeout(&self, timeout: Duration) -> Option<AiResult> {
        let (ticket, frame) = self.results.recv_timeout(timeout).ok()?;
        (self.state.lock().ticket == ticket).then_some(frame)
    }

    pub fn is_open(&self) -> bool {
        let mut state = self.state.lock();
        state.expire();
        state.breaker.is_open()
    }
    pub fn reenable(&self) {
        let mut state = self.state.lock();
        state.invalidate();
        state.breaker.reset();
    }
}

impl Drop for AiWorker {
    fn drop(&mut self) {
        // A vendor call may still be in progress. Closing the channel ends the
        // worker after that call without ever joining it on the input thread.
        self.state.lock().invalidate();
    }
}

fn infer(
    backend: &mut impl AiBackend,
    task: AiTask,
    previous: &mut String,
    cancelled: &impl Fn() -> bool,
) -> BoximeResult<Option<AiResult>> {
    let info = backend.backend_info();
    let context = NeuralPrompt::prepare(&task.context, info.max_context_chars);
    let common = previous
        .chars()
        .zip(context.chars())
        .take_while(|(a, b)| a == b)
        .count();
    // If a call is cancelled or fails, discard the cache before its next use.
    previous.clear();
    backend.truncate_kv_cache(common)?;
    if cancelled() {
        return Ok(None);
    }
    let effective_mode = match task.mode {
        AiTaskMode::Auto => {
            if task.candidates.is_empty() {
                AiTaskMode::IdlePredict
            } else {
                AiTaskMode::Rescore
            }
        }
        other => other,
    };
    if effective_mode == AiTaskMode::WarmupOnly {
        backend.warmup_context(&context)?;
        if !cancelled() {
            *previous = context;
        }
        return Ok(None);
    }
    let rescores = if effective_mode == AiTaskMode::Rescore && !task.candidates.is_empty() {
        let r = backend.rescore_candidates(&context, &task.candidates)?;
        if r.len() != task.candidates.len() || r.iter().any(|s| !s.is_finite()) {
            return Err(BoximeError::Ai("invalid candidate scores".into()));
        }
        r
    } else {
        Vec::new()
    };
    if cancelled() {
        return Ok(None);
    }
    let predictions = if effective_mode == AiTaskMode::IdlePredict {
        backend.predict_next_words(&context, 8)?
    } else {
        Vec::new()
    };
    if cancelled() {
        return Ok(None);
    }
    *previous = context;
    Ok(Some(AiResult {
        generation: task.generation,
        rescores,
        predictions,
        latency_us: 0,
        backend_name: info.name,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{BackendInfo, HeuristicMockBackend};

    fn task(generation: u64) -> AiTask {
        AiTask {
            generation: GenerationId(generation),
            context: "你".into(),
            candidates: vec!["好".into()],
            mode: AiTaskMode::Auto,
        }
    }

    struct BlockOnce {
        entered: Sender<()>,
        release: Receiver<()>,
        calls: Sender<String>,
    }
    impl AiBackend for BlockOnce {
        fn backend_info(&self) -> BackendInfo {
            HeuristicMockBackend.backend_info()
        }
        fn truncate_kv_cache(&mut self, _: usize) -> BoximeResult<()> {
            Ok(())
        }
        fn rescore_candidates(
            &mut self,
            context: &str,
            candidates: &[String],
        ) -> BoximeResult<Vec<f32>> {
            self.calls.send(context.into()).unwrap();
            if context == "first" {
                self.entered.send(()).unwrap();
                self.release.recv().unwrap();
            }
            HeuristicMockBackend.rescore_candidates(context, candidates)
        }
        fn predict_next_words(&mut self, context: &str, limit: usize) -> BoximeResult<Vec<String>> {
            assert_ne!(context, "first");
            HeuristicMockBackend.predict_next_words(context, limit)
        }
    }

    #[test]
    fn latest_wins_in_flight_and_in_queue() {
        let (entered, wait) = bounded(1);
        let (release, blocked) = bounded(1);
        let (calls, log) = bounded(4);
        let worker = AiWorker::spawn(
            BlockOnce {
                entered,
                release: blocked,
                calls,
            },
            Duration::from_secs(3),
        )
        .unwrap();
        assert!(worker.submit(AiTask {
            context: "first".into(),
            ..task(1)
        }));
        wait.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(worker.submit(AiTask {
            context: "second".into(),
            ..task(2)
        }));
        assert!(worker.submit(task(3)));
        assert!(!worker.submit(task(2)));
        release.send(()).unwrap();
        let frame = worker.recv_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(frame.generation, GenerationId(3));
        assert_eq!(frame.rescores, [1.]);
        assert!(frame.predictions.is_empty());
        assert_eq!(log.try_iter().collect::<Vec<_>>(), ["first", "你"]);
        assert!(worker.submit(AiTask {
            generation: GenerationId(4),
            context: "你".into(),
            candidates: vec![],
            mode: AiTaskMode::Auto,
        }));
        let nwp = worker.recv_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(nwp.generation, GenerationId(4));
        assert!(nwp.rescores.is_empty());
        assert_eq!(nwp.predictions[0], "好");
        assert!(worker.try_recv().is_none());
    }

    #[test]
    fn deadline_visible_during_a_blocking_backend_call() {
        let (entered, wait) = bounded(1);
        let (release, blocked) = bounded(1);
        let (calls, _log) = bounded(2);
        let worker = AiWorker::with_breaker(
            BlockOnce {
                entered,
                release: blocked,
                calls,
            },
            Duration::from_millis(50),
            CircuitBreaker::new(1),
        )
        .unwrap();
        assert!(worker.submit(AiTask {
            context: "first".into(),
            ..task(1)
        }));
        wait.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(worker.recv_timeout(Duration::from_millis(60)).is_none());
        assert!(worker.is_open());
        release.send(()).unwrap();
        worker.reenable();
        assert!(worker.submit(task(2)));
        let frame = worker.recv_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(frame.generation, GenerationId(2));
    }

    #[test]
    fn timeout_suppresses_late_results_and_opens_breaker() {
        let worker =
            AiWorker::with_breaker(HeuristicMockBackend, Duration::ZERO, CircuitBreaker::new(1))
                .unwrap();
        assert!(worker.submit(task(1)));
        let start = Instant::now();
        while !worker.is_open() {
            assert!(start.elapsed() < Duration::from_secs(2));
            thread::yield_now();
        }
        assert!(worker.try_recv().is_none());
        assert!(!worker.submit(task(2)));
        worker.reenable();
        assert!(!worker.is_open());
    }

    #[test]
    fn warmup_only_advances_cache_silently_without_emitting_frame() {
        struct CountingWarmup {
            warmups: Sender<String>,
            truncates: Sender<usize>,
        }
        impl AiBackend for CountingWarmup {
            fn backend_info(&self) -> BackendInfo {
                HeuristicMockBackend.backend_info()
            }
            fn truncate_kv_cache(&mut self, keep: usize) -> BoximeResult<()> {
                let _ = self.truncates.send(keep);
                Ok(())
            }
            fn warmup_context(&mut self, context: &str) -> BoximeResult<()> {
                let _ = self.warmups.send(context.to_owned());
                Ok(())
            }
            fn rescore_candidates(&mut self, c: &str, xs: &[String]) -> BoximeResult<Vec<f32>> {
                HeuristicMockBackend.rescore_candidates(c, xs)
            }
            fn predict_next_words(&mut self, c: &str, n: usize) -> BoximeResult<Vec<String>> {
                HeuristicMockBackend.predict_next_words(c, n)
            }
        }
        let (w_tx, w_rx) = bounded(4);
        let (t_tx, t_rx) = bounded(4);
        let worker = AiWorker::spawn(
            CountingWarmup {
                warmups: w_tx,
                truncates: t_tx,
            },
            Duration::from_secs(2),
        )
        .unwrap();
        assert!(worker.submit(AiTask {
            generation: GenerationId(1),
            context: "你好".into(),
            candidates: vec![],
            mode: AiTaskMode::WarmupOnly,
        }));
        assert_eq!(w_rx.recv_timeout(Duration::from_secs(2)).unwrap(), "你好");
        assert!(worker.recv_timeout(Duration::from_millis(30)).is_none());

        // Subsequent idle prediction on same context preserves the warmed common prefix (2 chars).
        assert!(worker.submit(AiTask {
            generation: GenerationId(2),
            context: "你好".into(),
            candidates: vec![],
            mode: AiTaskMode::IdlePredict,
        }));
        let frame = worker.recv_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(frame.generation, GenerationId(2));
        assert!(!frame.predictions.is_empty());
        let truncs: Vec<usize> = t_rx.try_iter().collect();
        assert_eq!(truncs, vec![0, 2]);
        assert!(worker.diagnostics().1.is_some());
        worker.reset_context(GenerationId(3));
        assert!(worker.diagnostics().1.is_none());
        assert_eq!(t_rx.recv_timeout(Duration::from_secs(2)).unwrap(), 0);
        assert!(worker.submit(AiTask {
            context: "你好".into(),
            ..task(4)
        }));
        assert!(worker.recv_timeout(Duration::from_secs(2)).is_some());
        assert_eq!(t_rx.recv_timeout(Duration::from_secs(2)).unwrap(), 0);
    }
}
