//! See include/OsuCaptionCore.h for the borrowed UTF-8 lifetime contract.
use super::{Action, Local, Session, Stream};
use mimi_core::MAX_SUBTITLE_TEXT_BYTES;
use std::ffi::c_void;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::{ptr, slice, str};

#[repr(C)]
struct Text {
    bytes: *const u8,
    length: usize,
}

impl Text {
    fn borrowed(value: Option<&str>) -> Self {
        let value = value.unwrap_or_default();
        Self {
            bytes: value.as_ptr(),
            length: value.len(),
        }
    }

    // SAFETY: the C caller owns readable bytes for the full apply call.
    unsafe fn read(&self, limit: usize) -> Option<&str> {
        if self.length == 0 {
            return Some("");
        }
        if self.length > limit || self.bytes.is_null() {
            return None;
        }
        str::from_utf8(unsafe { slice::from_raw_parts(self.bytes, self.length) }).ok()
    }
}

#[repr(C)]
struct CaptionLine {
    id: Text,
    source: Text,
    translation: Text,
    is_final: bool,
}

type Emit = extern "C" fn(*mut c_void, CaptionLine);

#[no_mangle]
extern "C" fn osu_caption_create(mode: i32) -> *mut Session {
    catch_unwind(|| {
        let session = match mode {
            1 | 2 => Session::Cloud(Box::new(Stream::new(mode == 2))),
            3 => Session::Apple(Box::new(Local::new())),
            _ => return ptr::null_mut(),
        };
        Box::into_raw(Box::new(session))
    })
    .unwrap_or(ptr::null_mut())
}

// SAFETY: a session is exclusively owned by Swift, and cannot be destroyed or
// entered recursively while a callback is running.
#[no_mangle]
unsafe extern "C" fn osu_caption_apply(
    session: *mut Session,
    kind: i32,
    elapsed_ms: u64,
    input: CaptionLine,
    context: *mut c_void,
    emit: Option<Emit>,
) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let session = unsafe { session.as_mut() }?;
        let emit = emit?;
        let source = unsafe { input.source.read(MAX_SUBTITLE_TEXT_BYTES) }?;
        let translation = unsafe { input.translation.read(MAX_SUBTITLE_TEXT_BYTES) }?;
        let action = match kind {
            1 => Action::Source(source),
            2 => Action::Translation(translation),
            3 => Action::Turn,
            4 => Action::Settle,
            5 => Action::Finish,
            6 => Action::Local {
                id: unsafe { input.id.read(128) }?,
                source,
                translation: (!translation.is_empty()).then_some(translation),
                is_final: input.is_final,
            },
            _ => return None,
        };
        for line in session.apply(action, elapsed_ms) {
            emit(
                context,
                CaptionLine {
                    id: Text::borrowed(Some(&line.id)),
                    source: Text::borrowed(line.source.as_deref()),
                    translation: Text::borrowed(line.translation.as_deref()),
                    is_final: line.is_final,
                },
            );
        }
        Some(())
    }));
}

#[no_mangle]
unsafe extern "C" fn osu_caption_destroy(session: *mut Session) {
    // SAFETY: Swift deinit passes the pointer returned by create exactly once.
    if !session.is_null() {
        drop(unsafe { Box::from_raw(session) });
    }
}
