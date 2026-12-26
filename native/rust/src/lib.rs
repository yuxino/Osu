//! Session-local captions. No archive, provider credentials, transport or persistence.
use mimi_core::models::{SubtitleEvent, UtteranceRole};
use mimi_core::openai_transcript_committer::{OpenAITranscriptPairCommitter, TranscriptEvent};
use mimi_core::subtitle_reducer::{NoopArchive, SubtitleReducer};

mod ffi;

#[derive(Debug, Eq, PartialEq)]
struct Line {
    id: String,
    source: Option<String>,
    translation: Option<String>,
    is_final: bool,
}

enum Action<'a> {
    Source(&'a str),
    Translation(&'a str),
    Turn,
    Settle,
    Finish,
    Local {
        id: &'a str,
        source: &'a str,
        translation: Option<&'a str>,
        is_final: bool,
    },
}

struct Stream {
    committer: OpenAITranscriptPairCommitter,
    sequence: u64,
    open: bool,
}

impl Stream {
    fn new(gemini: bool) -> Self {
        let committer = if gemini {
            OpenAITranscriptPairCommitter::new_gemini()
        } else {
            OpenAITranscriptPairCommitter::default()
        };
        Self {
            committer,
            sequence: 1,
            open: false,
        }
    }

    fn advance(&mut self) {
        if self.open {
            self.sequence = self.sequence.wrapping_add(1);
            self.open = false;
        }
    }

    fn apply(&mut self, action: Action, elapsed_ms: u64) -> Vec<Line> {
        // OpenAI's optional timestamp refers to audio coverage, not delivery.
        // Gemini's quiet checkpoint instead uses a monotonic receipt clock.
        let timestamp = (elapsed_ms != u64::MAX).then_some(elapsed_ms);
        let can_close = matches!(action, Action::Finish | Action::Turn)
            || (matches!(action, Action::Settle) && self.committer.has_pending());
        let events = match action {
            Action::Source(text) => self.committer.append_source_delta(text, timestamp),
            Action::Translation(text) => self.committer.append_translation_delta(text, timestamp),
            Action::Turn if self.committer.is_stable_block_mode() => {
                self.committer.note_turn_complete(elapsed_ms);
                return vec![];
            }
            Action::Settle => self.committer.settle(elapsed_ms),
            Action::Finish | Action::Turn => self.committer.finish(),
            Action::Local { .. } => return vec![],
        };
        let mut lines = Vec::<Line>::new();
        for event in events {
            let (source, translation, is_final) = match event {
                TranscriptEvent::SourceDraft { text, .. } if !text.is_empty() => {
                    (Some(text), None, false)
                }
                TranscriptEvent::TranslationDraft(text) if !text.is_empty() => {
                    (None, Some(text), false)
                }
                TranscriptEvent::SubtitleFinalPair {
                    source,
                    translation,
                    ..
                } => (Some(source), Some(translation), true),
                // Both empty drafts from a retired block consume a single ID.
                _ => {
                    self.advance();
                    continue;
                }
            };
            let id = format!("mimi-{}", self.sequence);
            if is_final {
                // Upstream returns the unsplit preview immediately before a
                // commit. Don't flash that preview over the aligned prefix.
                while lines.last().is_some_and(|l| l.id == id) {
                    lines.pop();
                }
            }
            lines.push(Line {
                id,
                source,
                translation,
                is_final,
            });
            self.open = true;
            if is_final {
                self.advance();
            }
        }
        // An unpaired explicit tail resets without manufacturing a final pair.
        if can_close && !self.committer.has_pending() {
            self.advance();
        }
        lines
    }
}

struct Local {
    reducer: SubtitleReducer<NoopArchive>,
    awaiting_translation: bool,
}

impl Local {
    fn new() -> Self {
        Self {
            reducer: SubtitleReducer::new(0),
            awaiting_translation: false,
        }
    }

    fn apply(
        &mut self,
        id: &str,
        source: &str,
        translation: Option<&str>,
        is_final: bool,
    ) -> Option<Line> {
        let source = source.trim();
        let translation = translation.map(str::trim).filter(|t| !t.is_empty());
        let reducer = &mut self.reducer;
        // Numeric segment IDs also reject an unseen older translation whose
        // first result arrives after a later segment is already on screen.
        if let Ok(sequence) = id.parse::<u64>() {
            if !reducer.register_source_order(id, sequence.checked_add(1)?) {
                return None;
            }
        }
        if !reducer.can_start_identified_translation(id, source) {
            return None;
        }
        let before = &reducer.snapshot;
        let same = before.source.utterance_id.as_deref() == Some(id);
        if same {
            let same_text = before.source.text == source;
            if before.source.is_final && (!same_text || !is_final || translation.is_none()) {
                return None;
            }
            // A source-only revision invalidates a translation of the older
            // snapshot. Paired updates are serialized by AppleCaptionStream
            // and can legitimately replace a longer, speculative ASR draft.
            if translation.is_some() && !same_text && self.awaiting_translation {
                return None;
            }
            if same_text
                && before.source.is_final == is_final
                && (translation.is_none()
                    || (before.translation.utterance_id.as_deref() == Some(id)
                        && Some(before.translation.text.as_str()) == translation
                        && !self.awaiting_translation))
            {
                return None;
            }
        }
        if let Some(target) = translation.filter(|_| is_final) {
            reducer.apply(SubtitleEvent::IdentifiedFinalPair {
                utterance_id: id.into(),
                source: source.into(),
                translation: target.into(),
            });
        } else {
            reducer.apply(SubtitleEvent::UtteranceText {
                utterance_id: id.into(),
                role: UtteranceRole::Source,
                text: source.into(),
                is_final,
            });
            if let Some(target) = translation {
                reducer.apply(SubtitleEvent::UtteranceText {
                    utterance_id: id.into(),
                    role: UtteranceRole::Translation,
                    text: target.into(),
                    is_final: false,
                });
            }
        }
        let snapshot = &reducer.snapshot;
        if snapshot.source.utterance_id.as_deref() != Some(id) {
            return None;
        }
        self.awaiting_translation = translation.is_none();
        Some(Line {
            id: id.into(),
            source: Some(snapshot.source.text.clone()),
            translation: translation.map(|_| snapshot.translation.text.clone()),
            is_final: snapshot.source.is_final,
        })
    }
}

enum Session {
    Cloud(Box<Stream>),
    Apple(Box<Local>),
}

impl Session {
    fn apply(&mut self, action: Action, elapsed_ms: u64) -> Vec<Line> {
        match (self, action) {
            (Self::Cloud(stream), action) => stream.apply(action, elapsed_ms),
            (
                Self::Apple(local),
                Action::Local {
                    id,
                    source,
                    translation,
                    is_final,
                },
            ) => local
                .apply(id, source, translation, is_final)
                .into_iter()
                .collect(),
            _ => vec![],
        }
    }
}

#[cfg(test)]
mod tests;
