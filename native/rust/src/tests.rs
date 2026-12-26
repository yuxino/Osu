use super::*;

#[test]
fn openai_commits_only_the_shared_interval_and_rekeys_the_tail() {
    let mut s = Stream::new(false);
    let first = s.apply(Action::Source("Hello"), 500);
    assert_eq!(first[0].id, s.apply(Action::Source(" world."), 1000)[0].id);
    s.apply(Action::Source(" 次の文"), 2000);
    let out = s.apply(Action::Translation("你好世界。"), 1000);
    assert_eq!(out.len(), 2);
    assert_eq!(out[0].id, first[0].id);
    assert!(out[0].is_final);
    assert_eq!(out[0].source.as_deref(), Some("Hello world."));
    assert_eq!(out[0].translation.as_deref(), Some("你好世界。"));
    assert_ne!(out[0].id, out[1].id);
    assert_eq!(out[1].source.as_deref(), Some(" 次の文"));
    assert!(!out[1].is_final);
    s.apply(Action::Source("。"), 2000);
    let next = s.apply(Action::Translation("下一句。"), 2000);
    assert_eq!(next[0].id, out[1].id);
    assert!(next[0].is_final);
    assert!(s.apply(Action::Finish, 0).is_empty());
}

#[test]
fn untimed_openai_preserves_repetitions_and_waits_for_both_sides() {
    let mut s = Stream::new(false);
    let id = s.apply(Action::Source("「"), u64::MAX)[0].id.clone();
    s.apply(Action::Source("go "), u64::MAX);
    let out = s.apply(Action::Source("go!」"), u64::MAX);
    assert_eq!(out[0].id, id);
    assert_eq!(out[0].source.as_deref(), Some("「go go!」"));
    let pair = s.apply(Action::Translation("快走！"), u64::MAX);
    assert!(pair[0].is_final);
    assert_eq!(pair[0].id, id);
    let tail = s.apply(Action::Source("unfinished"), u64::MAX);
    assert!(s.apply(Action::Finish, 0).is_empty());
    assert_ne!(
        s.apply(Action::Translation("新句"), u64::MAX)[0].id,
        tail[0].id
    );
}

#[test]
fn gemini_cumulative_blocks_keep_late_fragments_without_duplicates() {
    let mut s = Stream::new(true);
    let id = s.apply(Action::Source("The"), 0)[0].id.clone();
    let out = s.apply(Action::Source("The window"), 100);
    assert_eq!(out[0].source.as_deref(), Some("The window"));
    assert!(s.apply(Action::Source("The window"), 105).is_empty());
    s.apply(Action::Translation("窗"), 200);
    assert!(s.apply(Action::Turn, 300).is_empty());
    assert!(s.apply(Action::Settle, 789).is_empty());
    s.apply(Action::Translation("窗户"), 790);
    assert!(s.apply(Action::Settle, 1289).is_empty());
    let out = s.apply(Action::Settle, 1290);
    assert_eq!(out[0].id, id);
    assert_eq!(out[0].translation.as_deref(), Some("窗户"));
    assert!(out[0].is_final);
    assert!(s.apply(Action::Finish, 0).is_empty());
}

#[test]
fn gemini_quiet_requires_two_lanes_and_retires_an_old_single_lane() {
    let mut s = Stream::new(true);
    let first = s.apply(Action::Source("old"), 0);
    assert!(s.apply(Action::Settle, 2000).is_empty());
    let second = s.apply(Action::Source("fresh"), 20_000);
    assert_ne!(second[0].id, first[0].id);
    assert_eq!(second[0].source.as_deref(), Some("fresh"));
    s.apply(Action::Translation("新鲜"), 20_100);
    assert!(s.apply(Action::Settle, 22_099).is_empty());
    let out = s.apply(Action::Settle, 22_100);
    assert!(out[0].is_final);
    assert_eq!(out[0].id, second[0].id);
}

#[test]
fn apple_snapshot_revisions_do_not_promote_a_stale_translation() {
    let mut s = Local::new();
    let first = s.apply("1", "First", None, false).unwrap();
    assert!(s.apply("1", "First", None, false).is_none());
    assert_eq!(
        s.apply("1", "First line", None, false).unwrap().id,
        first.id
    );
    assert!(s.apply("1", "First", Some("迟到"), true).is_none());
    let draft = s.apply("1", "First line", Some("第一"), false).unwrap();
    assert_eq!(draft.translation.as_deref(), Some("第一"));
    assert!(s.apply("1", "First line", Some("第一"), false).is_none());
    let pair = s.apply("1", "First line", Some("第一句"), true).unwrap();
    assert!(pair.is_final);
    assert!(s.apply("1", "First line", Some("重复"), true).is_none());
    assert!(s.apply("1", "More", None, false).is_none());
    assert!(s.reducer.snapshot.history.is_empty());
}

#[test]
fn apple_rejects_out_of_order_segments_and_keeps_identical_new_sentences() {
    let mut s = Local::new();
    let old = s.apply("a", "Already", None, false).unwrap();
    let new = s.apply("b", "Again", Some("再来"), false).unwrap();
    assert_ne!(old.id, new.id);
    assert!(s.apply("a", "Already", Some("已经"), true).is_none());
    let mut numeric = Local::new();
    for id in ["0", "3", "5"] {
        let pair = numeric.apply(id, "Again", Some("再来"), true).unwrap();
        assert_eq!(pair.id, id);
        assert!(pair.is_final);
    }
    assert!(numeric.apply("4", "stale", Some("过时"), true).is_none());
    assert_eq!(numeric.reducer.snapshot.source.text, "Again");
    assert!(numeric.reducer.snapshot.history.is_empty());
}

#[test]
fn apple_transcription_only_and_pending_terminal_translation() {
    let mut s = Local::new();
    let line = s.apply("0", "字幕", None, true).unwrap();
    assert_eq!(line.source.as_deref(), Some("字幕"));
    assert!(line.is_final && line.translation.is_none());
    assert!(s.apply("0", "草稿", None, false).is_none());
    let final_pair = s.apply("0", "字幕", Some("Subtitle"), true).unwrap();
    assert_eq!(final_pair.translation.as_deref(), Some("Subtitle"));
    assert!(s.apply("0", "字幕", Some("Subtitle"), true).is_none());
    assert!(s.apply("", "test", None, true).is_none());
    assert!(s.apply("1", "   ", None, false).is_none());
}

#[test]
fn apple_final_can_shorten_an_overpredicted_paired_draft() {
    let mut s = Local::new();
    let draft = s
        .apply("0", "Keep on going", Some("继续前进"), false)
        .unwrap();
    let corrected = s.apply("0", "Keep", Some("保留"), true).unwrap();
    assert_eq!(draft.id, corrected.id);
    assert!(corrected.is_final);
    assert_eq!(corrected.source.as_deref(), Some("Keep"));
    assert_eq!(corrected.translation.as_deref(), Some("保留"));
}
