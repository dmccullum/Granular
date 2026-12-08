// The C interface the Premiere Pro and After Effects effect calls into.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int32_t recipe;          // index into the effect's recipe list
    float grain;             // stage strengths; 1 is the recipe as saved
    float halation;
    float diffusion;
    float light;
    uint32_t seed_offset;
    uint64_t frame;          // the frame's place in the clip
    int32_t straight_alpha;  // 1 for Premiere Pro, 0 for After Effects
} GranularEffectSettings;

enum {
    GranularPixelARGB8 = 1,
    GranularPixelARGBFloat = 2,
    GranularPixelBGRA8 = 3,
    GranularPixelBGRAFloat = 4
};

/// Loads kernels and color stocks from the resource bundle at `resource_bundle_path`.
/// Returns NULL on failure. Call once; the result lives for the process.
void *granular_effect_create(const char *resource_bundle_path);

int32_t granular_effect_recipe_count(void *effect);
/// Writes the recipe's name, NUL-terminated and truncated to `capacity` bytes.
void granular_effect_recipe_name(void *effect, int32_t index, char *buffer, int32_t capacity);
/// The recipe selected in Granular, or 0.
int32_t granular_effect_default_recipe(void *effect);

/// Develops a BGRA float frame between two Metal buffers, encoding on `queue`.
/// Returns 0 on success.
int32_t granular_effect_render_metal(void *effect, void *queue,
                                     void *source, int64_t source_row_bytes,
                                     void *destination, int64_t destination_row_bytes,
                                     int32_t width, int32_t height,
                                     const GranularEffectSettings *settings);

/// Develops a frame in CPU memory. Returns 0 on success.
int32_t granular_effect_render_bitmap(void *effect,
                                      const void *source, int64_t source_row_bytes,
                                      void *destination, int64_t destination_row_bytes,
                                      int32_t width, int32_t height, int32_t format,
                                      const GranularEffectSettings *settings);

#ifdef __cplusplus
}
#endif
