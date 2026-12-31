use boxime_core::{EngineConfig, InputMode, KeyInput::*, SessionPrivacy::*};
use boxime_engine::BoximeEngine;
use boxime_ranker::UserLmStore;

#[test]
fn privacy_is_a_session_boundary_and_survives_mode_and_config_changes() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("test.db");
    let mut e = BoximeEngine::new(Default::default(), None, None, Some(&db)).unwrap();
    e.set_mode(InputMode::English);
    e.handle_input(Char { ch: 'a' });
    e.handle_input(Space);
    e.handle_input(Char { ch: 'x' });
    let clean = e.handle_input(BeginSession { privacy: Password });
    assert!(clean.preedit.is_empty() && clean.candidates.is_empty());
    e.update_config(EngineConfig::default()).unwrap();
    e.set_mode(InputMode::English);
    for ch in "boximetestword".chars() {
        let f = e.handle_input(Char { ch });
        assert_eq!(f.committed_text, Some(ch.to_string()));
        assert!(f.preedit.is_empty() && f.raw_input.is_empty() && f.candidates.is_empty());
        assert!(e.snapshot().committed_text.is_none());
    }
    e.handle_input(Space);
    e.handle_input(BeginSession { privacy: Private });
    e.handle_input(SetContext {
        left_context: "测试".into(),
    });
    e.handle_input(Backspace);
    let f = e.handle_input(Char { ch: 'a' });
    assert_eq!(f.candidates[0].user_preference, 0.);
    e.handle_input(DemoteCandidate { index: 0 });
    e.handle_input(Clear);
    for ch in "private".chars() {
        e.handle_input(Char { ch });
    }
    e.handle_input(SelectCandidate { index: 0 });
    e.handle_input(BeginSession { privacy: Normal });
    assert!(e.handle_input(Char { ch: 'a' }).candidates[0].user_preference > 0.);
    drop(e);
    let db = UserLmStore::open(db).unwrap();
    assert!(db.net_preference(None, "a", 0) > 0.);
    for word in ["boximetestword", "private"] {
        assert_eq!(db.net_preference(None, word, 0), 0.);
    }
}

#[test]
fn reset_orders_pending_writes_and_clears_cache_and_undo() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("test.db");
    let mut e = BoximeEngine::new(Default::default(), None, None, Some(&path)).unwrap();
    e.set_mode(InputMode::English);
    for _ in 0..100 {
        e.handle_input(Char { ch: 'a' });
        e.handle_input(Space);
    }
    e.reset_user_learning().unwrap();
    e.handle_input(Backspace);
    assert_eq!(
        e.handle_input(Char { ch: 'a' }).candidates[0].user_preference,
        0.
    );
    drop(e);
    assert_eq!(
        UserLmStore::open(path).unwrap().net_preference("a", "a", 0),
        0.
    );
}
