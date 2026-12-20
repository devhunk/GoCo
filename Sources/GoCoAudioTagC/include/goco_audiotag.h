// SPDX-License-Identifier: Apache-2.0
// Pure C ABI bridge over TagLib + Lyrico's frame-patching tag engine.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct GoCoTagProperty {
    const char *key;
    const char *const *values;
    size_t value_count;
} GoCoTagProperty;

typedef struct GoCoTagPicture {
    const uint8_t *data;
    size_t data_size;
    const char *mime_type;
    const char *description;
    const char *picture_type;
} GoCoTagPicture;

typedef struct GoCoTagMetadata {
    int32_t duration_ms;
    int32_t bitrate;
    int32_t sample_rate;
    int32_t channels;
    int32_t rating;          /* -1 = fall back to text tags, 0 = explicitly unrated, 1..5 = stars */
    int32_t picture_support; /* 0 = CoverOnly (MP4), 1 = FrontAndBack (APE), 2 = Typed */
    GoCoTagProperty *properties;
    size_t property_count;
    GoCoTagPicture *pictures;
    size_t picture_count;
} GoCoTagMetadata;

typedef struct GoCoTagUpdate {
    const char *key;
    const char *value;
} GoCoTagUpdate;

typedef struct GoCoTagPictureInput {
    const uint8_t *data;
    size_t data_size;
    const char *mime_type;
    const char *description;
    const char *picture_type;
} GoCoTagPictureInput;

/* Reads metadata from a borrowed file descriptor (duplicated internally).
 * On success, fills *out_metadata; caller must release with goco_tag_free_metadata. */
bool goco_tag_read_fd(int fd, bool read_pictures, GoCoTagMetadata *out_metadata);

/* Releases all heap allocations held by metadata and zeroes the struct. */
void goco_tag_free_metadata(GoCoTagMetadata *metadata);

/* Writes updates to a borrowed read-write file descriptor (duplicated internally).
 * rating: -1 leaves rating untouched, 0 clears rating, 1..5 sets stars.
 * update_pictures: when false, existing embedded pictures are untouched;
 *                  when true, pictures replaces them (picture_count == 0 clears them). */
bool goco_tag_write_fd(int fd,
                       const GoCoTagUpdate *updates,
                       size_t update_count,
                       int32_t rating,
                       const GoCoTagPictureInput *pictures,
                       size_t picture_count,
                       bool update_pictures);

/* Returns a static UTF-8 ID3v1 genre name, or NULL if index is out of range. */
const char *goco_tag_id3_genre_name(int32_t index);

#ifdef __cplusplus
} /* extern "C" */
#endif
