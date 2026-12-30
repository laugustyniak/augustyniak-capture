// A deliberately tiny C ABI over tinyasr (https://github.com/dkaraush/tinyasr),
// in the style of `augustyniak_whisper.h`: everything version-sensitive is
// resolved in C against the header the library was built with, and only these
// three functions cross into Dart.
//
// **A panic inside the engine kills the whole app.** tinyasr's release profile
// sets `panic = "abort"`, and nothing on the C side of the boundary can catch
// that — building with `panic = "unwind"` would not help either, because an
// unwind may not cross `extern "C"`. The recording itself is safe, verified and
// on disk before this runs. **The app may not be:** an interrupted capture is
// queued again at the next launch, so audio that panics the engine every time
// would abort the app on every launch until the capture's profile changes.
#ifndef AUGUSTYNIAK_TINYASR_H
#define AUGUSTYNIAK_TINYASR_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define AUG_EXPORT __attribute__((visibility("default")))

// Transcribes a whole buffer of 16 kHz mono 32-bit float PCM.
//
// Returns 0 on success, non-zero on failure. `*out_text` receives a
// heap-allocated NUL-terminated UTF-8 string owned by the caller, released with
// `aug_tinyasr_string_free`. It is NULL only on a failure that could not even
// allocate its reason. On failure it is the reason. On success it is a
// JSON array holding one array per piece the engine returned, each of
// `{"text", "start", "end"}` word objects, `"join": true` marking a word
// written without a space before it. The Dart side joins them: it has a JSON
// parser and this file would have to write one.
//
// `language` is required: tinyasr never guesses, and NULL or "" is an error.
AUG_EXPORT int32_t aug_tinyasr_transcribe(const char *model_path,
                                          const char *vad_path,
                                          const float *pcm,
                                          int32_t n_samples,
                                          const char *language,
                                          int32_t n_threads,
                                          char **out_text);

AUG_EXPORT void aug_tinyasr_string_free(char *text);

// Non-NULL whenever the library loaded, so the Dart side can prove it is
// talking to this shim rather than to something else with the same file name.
AUG_EXPORT const char *aug_tinyasr_abi_version(void);

#ifdef __cplusplus
}
#endif

#endif  // AUGUSTYNIAK_TINYASR_H
