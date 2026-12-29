use super::BoximeEngine;
use boxime_core::{BoximeError, BoximeResult, EngineSnapshot, GenerationId, KeyInput};
use boxime_rime::{RimeCommand, RimeFrame, RimeStatus, RimeWorker};
use std::{
    path::Path,
    time::{Duration, Instant},
};

impl BoximeEngine {
    pub(super) fn deploy(&mut self, shared: &Path, user: &Path) -> BoximeResult<()> {
        let worker = RimeWorker::spawn(None)?;
        let rx = worker.submit(
            GenerationId::default(),
            RimeCommand::Deploy {
                shared_data_dir: shared.into(),
                user_data_dir: user.into(),
            },
        )?;
        match rx.recv().map_err(|e| BoximeError::Rime(e.to_string()))?? {
            RimeStatus::Ready => self.rime = Some(worker),
            RimeStatus::Unavailable(reason) => tracing::warn!(%reason, "Rime unavailable"),
            _ => return Err(BoximeError::Rime("unexpected deployment status".into())),
        }
        Ok(())
    }

    pub(super) fn select_schema(&mut self, schema: String, start: Instant) -> EngineSnapshot {
        self.last_snapshot = EngineSnapshot::empty(self.generation, self.mode.clone());
        if let Some(worker) = &self.rime {
            // Dependent session edits must share a worker generation.
            let _ = worker.submit(self.generation, RimeCommand::ClearComposition);
            let frame = worker
                .submit(self.generation, RimeCommand::SelectSchema(schema))
                .ok()
                .and_then(|rx| rx.recv().ok())
                .and_then(Result::ok);
            if let Some(RimeStatus::Frame(f)) = frame
                && f.handled
            {
                self.native_ready = true;
                return self.native_snapshot(Some(f), None, start);
            }
        }
        self.native_snapshot(None, None, start)
    }

    pub(super) fn native_snapshot(
        &mut self,
        frame: Option<RimeFrame>,
        committed: Option<String>,
        start: Instant,
    ) -> EngineSnapshot {
        let mut out = self.last_snapshot.clone();
        out.generation = self.generation;
        out.latency_us = 0;
        out.backend_tag = if self.native_ready {
            "rime"
        } else {
            "rime-unavailable"
        }
        .into();
        out.committed_text = committed;
        if let Some(f) = frame {
            self.raw_input.clone_from(&f.raw_input);
            out.raw_input = f.raw_input;
            out.preedit = f.preedit;
            out.candidates = f.candidates;
            if out.committed_text.is_none() {
                out.committed_text = f.committed_text;
            }
        }
        if let Some(text) = &out.committed_text {
            self.commit(text, false);
        }
        self.publish(out, start)
    }

    pub(super) fn native_input(&mut self, input: KeyInput, start: Instant) -> EngineSnapshot {
        use KeyInput::*;
        let key = |keycode| RimeCommand::ProcessKey { keycode, mask: 0 };
        let mut committed = None;
        let command = match input {
            Char { ch } => key(ch as i32),
            T9Digit { digit: d @ 0..=9 } => key((b'0' + d) as i32),
            Segment => key(39),
            Backspace => key(0xff08),
            Space => key(32),
            Enter => key(0xff0d),
            Clear => RimeCommand::ClearComposition,
            SelectCandidate { index } if index < self.last_snapshot.candidates.len() => {
                RimeCommand::SelectCandidate(self.last_snapshot.candidates[index].id as usize)
            }
            LoadMoreSingles => key(0xff56),
            CommitText { text } => {
                committed = Some(text);
                RimeCommand::ClearComposition
            }
            CommitPair { open, close } => {
                committed = Some(open + &close);
                RimeCommand::ClearComposition
            }
            SetContext { left_context } => {
                self.set_context(left_context);
                return self.native_snapshot(None, None, start);
            }
            _ => return self.native_snapshot(None, None, start),
        };
        if self.native_ready
            && let Some(worker) = &self.rime
        {
            if let Ok(rx) = worker.submit(self.native_generation, command) {
                self.native_replies.push_back(rx);
            }
            let mut frame = None;
            while let Some(rx) = self.native_replies.front() {
                let budget = Duration::from_millis(4).saturating_sub(start.elapsed());
                match rx.recv_timeout(budget) {
                    Ok(Ok(RimeStatus::Frame(mut f))) => {
                        if let Some(text) = f.committed_text.take() {
                            committed.get_or_insert_with(String::new).push_str(&text);
                        }
                        frame = Some(f);
                    }
                    Err(crossbeam_channel::RecvTimeoutError::Timeout) => break,
                    _ => self.native_ready = false,
                }
                self.native_replies.pop_front();
            }
            return self.native_snapshot(frame, committed, start);
        }
        self.native_snapshot(None, committed, start)
    }
}
