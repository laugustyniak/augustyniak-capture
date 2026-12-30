#include "augustyniak_tinyasr.h"

#include <stdlib.h>
#include <string.h>

#include "tinyasr.h"

#define AUG_ABI_VERSION "augustyniak-tinyasr-1"

// One second of audio per push, so the engine's bounded sliding window stays
// bounded: it is drained between pushes rather than handed the whole capture.
#define AUG_PUSH_SAMPLES 16000

typedef struct {
  char *data;
  size_t length;
  size_t capacity;
} aug_buffer;

static int aug_append(aug_buffer *buffer, const char *text) {
  const size_t length = strlen(text);
  if (buffer->length + length + 1 > buffer->capacity) {
    const size_t capacity = (buffer->length + length + 1) * 2;
    char *data = (char *)realloc(buffer->data, capacity);
    if (data == NULL) return 0;
    buffer->data = data;
    buffer->capacity = capacity;
  }
  memcpy(buffer->data + buffer->length, text, length + 1);
  buffer->length += length;
  return 1;
}

static int32_t aug_fail(char **out_text, const char *reason) {
  *out_text = strdup(reason);
  return 1;
}

// Each string `tinyasr_file_next` returns is valid only until the next call, so
// it is copied out here and now.
static int aug_drain(tinyasr_file *file, aug_buffer *buffer) {
  const char *piece;
  while ((piece = tinyasr_file_next(file)) != NULL) {
    if (buffer->length > 1 && !aug_append(buffer, ",")) return 0;
    if (!aug_append(buffer, piece)) return 0;
  }
  return 1;
}

const char *aug_tinyasr_abi_version(void) { return AUG_ABI_VERSION; }

void aug_tinyasr_string_free(char *text) { free(text); }

int32_t aug_tinyasr_transcribe(const char *model_path, const char *vad_path,
                               const float *pcm, int32_t n_samples,
                               const char *language, int32_t n_threads,
                               char **out_text) {
  if (out_text == NULL) return 1;
  *out_text = NULL;

  if (model_path == NULL || vad_path == NULL) {
    return aug_fail(out_text, "No model path was given.");
  }
  if (pcm == NULL || n_samples <= 0) {
    return aug_fail(out_text, "The decoded audio was empty.");
  }
  if (language == NULL || language[0] == '\0') {
    return aug_fail(out_text,
                    "This on-device model needs a language and the profile "
                    "names none.");
  }

  char error[512] = {0};
  tinyasr_models *models =
      tinyasr_load_file(model_path, vad_path, error, sizeof error);
  if (models == NULL) {
    return aug_fail(out_text, error[0] != '\0'
                                  ? error
                                  : "The model files could not be loaded.");
  }
  if (n_threads > 1) tinyasr_set_threads(models, (uint32_t)n_threads);

  tinyasr_file *file =
      tinyasr_file_new(models, language, 0, error, sizeof error);
  if (file == NULL) {
    tinyasr_free(models);
    return aug_fail(out_text, error[0] != '\0'
                                  ? error
                                  : "The model refused this language.");
  }

  aug_buffer buffer = {NULL, 0, 0};
  int ok = aug_append(&buffer, "[");
  for (int32_t at = 0; ok && at < n_samples; at += AUG_PUSH_SAMPLES) {
    const int32_t left = n_samples - at;
    tinyasr_file_push(file, pcm + at,
                      (size_t)(left < AUG_PUSH_SAMPLES ? left
                                                       : AUG_PUSH_SAMPLES));
    ok = aug_drain(file, &buffer);
  }
  if (ok) {
    tinyasr_file_finish(file);
    ok = aug_drain(file, &buffer) && aug_append(&buffer, "]");
  }

  tinyasr_file_free(file);
  tinyasr_free(models);

  if (!ok) {
    free(buffer.data);
    return aug_fail(out_text, "Out of memory assembling the transcript.");
  }
  *out_text = buffer.data;
  return 0;
}
