#ifndef OSU_CAPTION_CORE_H
#define OSU_CAPTION_CORE_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define OSU_OPENAI 1
#define OSU_GEMINI 2
#define OSU_APPLE 3
#define OSU_SOURCE 1
#define OSU_TRANSLATION 2
#define OSU_TURN 3
#define OSU_SETTLE 4
#define OSU_FINISH 5
#define OSU_LOCAL 6

typedef struct OsuCaptionSession OsuCaptionSession;
typedef struct { const uint8_t *bytes; size_t length; } OsuText;
typedef struct { OsuText id, source, translation; bool is_final; } OsuCaptionLine;
typedef void (*OsuCaptionEmit)(void *context, OsuCaptionLine line);

// A session is owned by one caller. Calls must be serialized and non-reentrant.
// Input UTF-8 is borrowed until apply returns. Each output is valid only during
// its synchronous callback. Zero length represents an absent field.
OsuCaptionSession *osu_caption_create(int32_t mode);
void osu_caption_apply(OsuCaptionSession *session, int32_t action, uint64_t elapsed_ms,
                       OsuCaptionLine input, void *context, OsuCaptionEmit emit);
void osu_caption_destroy(OsuCaptionSession *session);

#ifdef __cplusplus
}
#endif
#endif
