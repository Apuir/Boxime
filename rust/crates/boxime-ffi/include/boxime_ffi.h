#ifndef BOXIME_FFI_H
#define BOXIME_FFI_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BoximeHandle BoximeHandle;

/* Inputs are borrowed NUL-terminated UTF-8. JSON uses snake_case enum names.
 * NULL config, prefs and punctuation select defaults. All paths are optional.
 * Supply both Rime directories to deploy. Keep mapped files immutable.
 * Errors return NULL or false. Free each non-NULL JSON result exactly once
 * with boxime_string_free. Destroy handles only after all calls have returned. */
BoximeHandle *boxime_engine_create(const char *config_json, const char *lexicon_path,
    const char *lm_path, const char *user_db_path, const char *rime_shared_dir,
    const char *rime_user_dir);
void boxime_engine_destroy(BoximeHandle *handle);
/* Example mode {"type":"pinyin_t9"} and input {"kind":"t9_digit","digit":6} */
char *boxime_engine_set_mode(BoximeHandle *handle, const char *mode_json);
char *boxime_engine_handle_input(BoximeHandle *handle, const char *input_json);
/* NULL when no refinement is ready. */
char *boxime_engine_poll_ai(BoximeHandle *handle);
char *boxime_convert(const char *request);
char *boxime_strokes_query(const char *rime_root, const char *request_json);
char *boxime_engine_reselect(BoximeHandle *handle, const char *request);
char *boxime_engine_words(BoximeHandle *handle, const char *command);
bool boxime_engine_reset_learning(BoximeHandle *handle);
/* Plain string, e.g. "flypy:xx=han,mp=yue". Empty selects full Pinyin. */
bool boxime_shuangpin_validate(const char *scheme);
bool boxime_engine_update_config(BoximeHandle *handle, const char *config_json);
bool boxime_engine_reload_lexicon(BoximeHandle *handle, const char *lexicon_path,
    const char *emoji_map_path);
char *boxime_lexicon_compile_dir(const char *source_dir, const char *out_bxlex_path);
char *boxime_lexicon_compile_schema(const char *source_dir, const char *schema_id,
    const char *out_bxlex_path);
bool boxime_engine_attach_ai(BoximeHandle *handle, const char *model_dir, const char *ort_lib_path);
bool boxime_engine_replace_models(BoximeHandle *handle, const char *model_dir, const char *lm, const char *ort);
char *boxime_engine_ai_status(BoximeHandle *handle);
char *boxime_layout_build(const char *kind_json, const char *prefs_json, const char *punct_json);
char *boxime_theme_palette(const char *style_json, bool dark, uint32_t seed_argb);
/* Coordinates and sizes are in pixels. Positive dy points upwards. */
char *boxime_bubble_geometry(int32_t host_width, float key_left, float key_top,
    float key_right, float key_bottom, float per_item_width, uint32_t item_count,
    float body_height, float screen_margin, float corner_radius);
bool boxime_is_swipe_up(float dx, float dy, float key_height, float ratio,
    float direction_tan, float touch_slop);
void boxime_string_free(char *ptr);

#ifdef __cplusplus
}
#endif
#endif
