// The boundary between the portable Zig application and the host platform.
// The platform owns the window, GPU, fonts and menus; it contains no editor logic.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// ---- drawing ---------------------------------------------------------------

enum { FC_KIND_BOX = 0, FC_KIND_BORDER = 1, FC_KIND_GLYPH = 2, FC_KIND_LINE = 3, FC_KIND_WAVEFORM = 4, FC_KIND_THUMB = 5, FC_KIND_STAR = 6, FC_KIND_WHEEL = 7, FC_KIND_SCOPE = 8 };
// For FC_KIND_SCOPE, in `width` of the instance.
enum { FC_SCOPE_WAVE, FC_SCOPE_VECTORS, FC_SCOPES };

// One UI primitive. Coordinates are in points; colors are display-encoded.
typedef struct {
    float rect[4];   // x0 y0 x1 y1
    float uv[4];     // texture rect, or line end points
    float color[4];
    float clip[4];   // x0 y0 x1 y1
    float kind, radius, width, pad;
} FcInstance;

enum { FC_MASKS = 28, FC_BANDS = 9, FC_SLICES = 7, FC_RINGS = (FC_MASKS + 1) * (FC_SLICES + 1) };

typedef struct {
    float view[4];        // viewer area in points
    float to_source_x[4]; // source.x = dot(xyz, (px, py, 1)), normalised to 0..1
    float to_source_y[4];
    float to_source_w[4]; // what to divide both by
    float crop[4];        // visible crop in points
    float background[4];
    float lens_center[4]; // lens centre x y and image size, source pixels
    float lens_k[4];      // k1 k2 k3 and fill scale
    float film_center[4]; // the same for the lens that exposed the film: its centre, and that of the film
    float film_k[4];
    float film_r[4];      // what makes a squared radius relative, its limit, and 1 to apply it
    float outside;        // brightness of the picture outside the crop, 0 hides it
    float nearest;        // 1 = show real pixels when magnified
    float undistort;      // squared radius up to which lens_k bends, 0 = not at all
    float overlay;        // which mask to show in red, counting from 1
    float mask_scale[2];  // from a position in the picture to one in the masks
    float mask_count;
    float split;          // left of this, in points, is the picture before editing
    float detail[4];      // masking, edges kept, 1 for a negative, 1 to use any of this
    float detail_tone[4]; // film base and range, from a position in the picture to one in the layers
    float mix_a[FC_MASKS + 1][4];    // sharpening, blur, texture, clarity; overall, then what each mask adds
    float mix_b[FC_MASKS + 1][4];    // dehaze, fog; the first says whether there is any fog
    float vignette_at[4]; // its centre, in points, and what makes a distance from there relative
    float vignette[4];    // where it begins and ends, and its stops
    float proof[4];       // 1 = as in print, but not left of the split, where it is the edited picture then; in color the second is 1 to mark what the paper can't show
    float marks[4];       // 1 = pure black and white marked, 2 = tones shown as zones, in monochrome only; the zone to show in red, or -1
    float strip_line[4];  // test strip: its darkest or softest and its lightest or hardest end, as shares of the crop
    float strip[4];       // its number of bands, 0 for none, the light that each band adds, and how many tone tables each has of its own, 0 if they share those of the picture
    float strip_hdr[FC_BANDS][4]; // `hdr` for each band, if they have their own tables
    float mottle[4];      // stops to add for each one of mottle, to the picture and to the one before editing; from a position in the picture to one in the mottle
    float hdr[4];         // in color, only the third counts: how many stops above white there is room for; otherwise log2 of the light from which on highlights are brightened, how much more makes a stop, the most stops, 0 for none, and the tone where it starts
    float hdr_smooth[4];  // how far to go by the light without grain, 0 to 1, and how many stops to dim the shadows; from a position in the picture to one in that
} FcImageView;

// How the shader finishes a picture in color. Made by Finish.forShader in src/pipeline/color/color.zig.
typedef struct {
    float camera[3][4]; // from the colors of the camera to Fotochema Wide Gamut, by rows
    float screen[3][4]; // from there to sRGB or Display P3
    float window[3][4]; // and from that to what `bend` says
    float scale[4];     // of the channels, for another white balance than the scan has; the most light that still has color
    float knee[4];      // fitting colors into that: how slowly each channel gets there; the number of bands there are tables for
    float bend[4];      // where that begins, its power, the root of the brightest light in the tables, and what comes out: 0 for tones as they are, 1 for tones in sRGB beyond 0 and 1, 2 for light, for video
    float to_cones[3][4]; // Oklab: from Fotochema Wide Gamut to the cones, back, and from the cube roots of the cones
    float of_cones[3][4];
    float oklab[3][4];
    float chroma[4];    // saturation, color boost, how strong a color is that gets half of the boost, and the number of masks
    float mask_chroma[FC_MASKS][4]; // what each mask adds to the first two, and to `turn`; 1 if it has slices
    float from_oklab[3][4]; // to the cube roots of the cones
    float turn[4];      // how far hues turn, in degrees; 1 if there are slices; how strong a color is, for how light it is, that gets half of their density; 1 if masks have some
    float slices[FC_RINGS][4]; // slices.Ring in src/pipeline/color/slices.zig, of the picture and then of each mask: a hue, and for it a turn, both in radians, the saturation to add, and how many stops darker; the first again at the end
    float tone_base[4]; // InColors.Tones in src/pipeline/detail/detail.zig; the fourth is 1 for a negative
    float tone_range[4]; // the fourth is the gamut that `screen` goes to, an fwg.Gamut
    float profile[4];   // of a profile of Lightroom: how much of the cooler light there is, and 1 to use its tone curve
    float measured[3][4]; // from Fotochema Wide Gamut to where clipping is marked
    float above[4];     // HDR: how many stops above white it goes, 0 for none; from where to where a sensor that gets full loses its color; what is added to light before comparing it
    float shine[4];     // HDR of film in color: 1 if it is that, whose tables for HDR say how many stops brighter each color gets; `color` or `slide_color`, and `start` of hdr.Settings
    float film_look[4]; // film_look.Effect in src/pipeline/color/film_look/film_look.zig: the amount of the look, 0 for none, halation, 1 to use the layers with the glow, and grain
    float film_grain[4]; // how wide its two lattices are, and the place that it grows from, in pixels of the scan
    float film_silver[4]; // how much bleach bypass there is
    float film_style[4]; // of its grain: what each color has of its own, how much of that is coarse, and how much it is like sand
} FcColorFinish;

// A frame of video, 10 bits a channel: v210, or r210 if `rgb`.
typedef struct {
    uint32_t width, height;
    uint32_t row;         // bytes
    uint32_t rgb;
    float gamma;          // of the monitor, 0 for the curve of sRGB; not for HDR
    float peak;           // HDR with the PQ curve in Rec. 2020 up to this many nits, or 0 for the normal picture in Rec. 709
    uint32_t light;       // what was drawn is light with the primaries of the monitor, rather than tones in sRGB
} FcVideo;
enum { FC_WHITE_NITS = 203 }; // where white is in HDR

typedef struct {
    const FcInstance *instances;
    size_t count;
    FcImageView image;
    bool has_image;
    bool own_before;  // what is left of the split has pixels of its own, before editing
} FcFrame;

typedef struct {
    float u0, v0, u1, v1;  // atlas position
    float x, y, w, h;      // offset from the pen on the baseline, points
    float advance;
} FcGlyph;

enum { FC_FONT_BODY = 0, FC_FONT_STRONG = 1, FC_FONT_TITLE = 2, FC_FONT_COUNT = 3 };

// ---- platform services, called by the application --------------------------

void fc_run(const char *shaders);
bool fc_headless_init(const char *shaders);
bool fc_headless_render(const char *png_path, float width, float height, float scale); // no file without a path
// As a JPEG in memory, to be freed with free(); NULL if that failed. `region` is x0 y0 x1 y1 in points.
uint8_t *fc_headless_jpeg(float width, float height, float scale, const float *region, float quality, size_t *size);
// Print questions and wait for the answer, rather than take it to be yes.
void fc_headless_ask(void);
// Something typed into the text field that is open, and Return.
void fc_type_text(const char *text);
// Pictures of the window and `fc_headless_picture` come out this many stops darker
// from now on, which gives room for HDR to be looked at.
void fc_headless_dim(float stops);
// The frame a video monitor would get, as it is sent. `row` is worked out here.
bool fc_headless_video(const char *path, FcVideo video);
bool fc_headless_clip(const char *png_path); // the picture that was copied; script runs have a clipboard of their own

void fc_submit(const FcFrame *frame);  // only valid inside fc_app_render
// Draw the picture that was last uploaded in this size and put it on the
// clipboard. Not inside fc_app_render.
bool fc_copy_picture(const FcImageView *view, bool own_before, uint32_t width, uint32_t height);
// The same as a JPEG, as fc_headless_jpeg.
uint8_t *fc_headless_picture(const FcImageView *image, bool own_before, uint32_t width, uint32_t height, float quality, size_t *size);
void fc_request_redraw(void);          // main thread
void fc_request_redraw_in(double seconds);
void fc_wake(void);                    // any thread; leads to fc_app_wake
void fc_show_open_dialog(void);
// Shows the picture over a whole screen, in a window of its own, or closes that.
// True if it is on another screen than the program, which goes on beside it.
bool fc_set_fullscreen(bool on);
// Asks for a folder; leads to fc_app_menu(command, path). `start` may be "".
void fc_choose_folder(int command, const char *message, const char *start);
// The same for a RAW file.
void fc_choose_raw(int command, const char *message, const char *start);
// The same for a catalog of another program. `types` are its endings, with spaces between
// them, and `usual` is the folder in Pictures where it puts them, if it has one.
void fc_choose_catalog(int command, const char *message, const char *types, const char *usual);
// Small strings remembered between launches. "" if never set.
void fc_get_setting(const char *key, char *out, size_t size);
// Nothing is saved until this is called, so that scripts leave no trace.
void fc_keep_settings(void);
void fc_set_setting(const char *key, const char *value);
// For script runs: a setting for as long as the app runs, ahead of the saved one.
void fc_set_setting_for_run(const char *key, const char *value);
// Pops up a menu at a point of the window; a choice leads to fc_app_menu.
// Items with a group go into that submenu, and into `subgroup` within it.
// An item without a title is a separator. Everything is copied. Without a
// window the items are printed instead.
typedef struct {
    const char *title, *group, *subgroup;  // the last two may be null
    const char *value;                     // passed back, may be null
    int command;
    bool checked, disabled;
} FcMenuItem;
void fc_popup_menu(const FcMenuItem *items, size_t count, float x, float y);
// A small window with fields to fill in, one under the other; what is filled in
// leads to fc_app_field, and OK or Cancel to fc_app_fields_done. Showing it again
// brings it up to date, but leaves alone a field that is being typed in and
// those with something the app refused. A place is "latitude, longitude", and can
// be picked on a map. The buttons are as many as the first time.
// Any text will do for SUGGEST and PICK, too. The list of SUGGEST opens and
// narrows down while typing; the one of PICK is short and only opens when asked to.
enum { FC_FIELD_LINE, FC_FIELD_PARAGRAPH, FC_FIELD_SUGGEST, FC_FIELD_CHOICE, FC_FIELD_PLACE, FC_FIELD_PICK };
typedef struct {
    const char *label, *hint;
    const char *group;  // a heading to put above it, may be null
    const char *value;
    int kind;
    bool mixed;  // for several pictures that differ; value is empty then, and hint says so
    bool changed;  // will be saved; marked with a dot, which leads to fc_app_field_back
} FcField;
typedef struct {
    const char *title, *help;
    int command;
    bool enabled;
} FcFieldsButton;
void fc_show_fields(const char *title, const FcField *fields, size_t count, const FcFieldsButton *buttons, size_t button_count);
// What to suggest for a field, or the choices it has. Copied.
void fc_suggest(size_t field, const char *const *values, size_t count);
bool fc_fields_open(void);
void fc_attend_fields(void);  // the user has to deal with it first
void fc_close_fields(void);   // without telling the app
bool fc_headless_fields(const char *png_path);

// A window with what is written in the original file, under headings where `group`
// changes. Everything is copied. With a note there are no rows, and it says why.
// Showing it again replaces what is in it; `front` also brings it to the front.
typedef struct {
    const char *group, *name, *value;
} FcInspectorRow;
void fc_show_inspector(const char *title, const FcInspectorRow *rows, size_t count, const char *note, bool front);
bool fc_inspector_open(void);  // until the user closes it
bool fc_headless_inspector(const char *png_path);
// The properties in an XMP packet, by their paths. Any thread.
typedef void (*FcXmpFn)(void *context, const char *name, const char *value);
void fc_xmp_tags(const char *packet, size_t size, FcXmpFn found, void *context);

// Profiles of printers and papers.
typedef struct { char path[1024], name[128]; } FcPaper;
// Those that are installed, at most `max`. Returns how many.
size_t fc_installed_papers(FcPaper *out, size_t max);
// The name of one. False if the file isn't a profile of a printer.
bool fc_paper_name(const char *path, char *name, size_t size);
// Asks for one; leads to fc_app_menu(command, path).
void fc_choose_paper(int command, const char *message);
// The same for a table of colors: .cube, or a profile of Lightroom.
void fc_choose_process(int command, const char *message);
// What `count` colors look like in print, with the paper as white. Both are
// display-encoded sRGB, or Display P3 if `wide`, three numbers each, and may be the same memory. `white`
// becomes the XYZ of the paper. Any thread. False if the profile can't be used.
bool fc_proof(const char *path, bool relative, bool wide, const float *rgb, size_t count, float *out, float *white);

// Which metadata to write into exported files.
enum { FC_INCLUDE_INFO = 1, FC_INCLUDE_LOCATION = 2, FC_INCLUDE_COPYRIGHT = 4 };

// The choices of the export dialogs. The numbers are those of the lists there.
enum { FC_RESIZE_OFF, FC_RESIZE_LONG, FC_RESIZE_SHORT, FC_RESIZE_MEGAPIXELS, FC_RESIZE_PERCENT };
enum { FC_SHARPEN_OFF, FC_SHARPEN_SCREEN, FC_SHARPEN_MATTE, FC_SHARPEN_GLOSSY };
enum { FC_COLOR_IF_TONED, FC_COLOR_NEVER };
enum { FC_GAMUT_SRGB, FC_GAMUT_P3 };
enum { FC_JXL_HDR_OFF, FC_JXL_HDR_MAP, FC_JXL_HDR_ONLY };
enum { FC_PLACE_LATER, FC_PLACE_BESIDE, FC_PLACE_FOLDER };            // where files go
enum { FC_EXISTING_NUMBER, FC_EXISTING_REPLACE, FC_EXISTING_SKIP, FC_EXISTING_ASK };  // if one is there
typedef struct {
    int format;
    float quality;
    bool lossless;
    int include;     // FC_INCLUDE_ bits
    int resize;
    float size;      // pixels, megapixels or percent
    bool enlarge;
    int sharpen, strength;  // low, standard, high
    int color;
    int gamut;       // of pictures in color
    bool hdr;        // JPEG only, for pictures that have it on
    int jxl_hdr;     // JPEG XL, the same
    int place;
    char folder[1024];      // for FC_PLACE_FOLDER
    bool in_subfolder;
    char subfolder[128];
    char pattern[256];      // file name without extension, see src/output/export/naming.zig
    int existing;
} FcExportOptions;
typedef struct {
    const char *name;
    FcExportOptions options;
    bool fixed;      // can't be deleted
} FcExportPreset;
// What the dialogs offer, also one that is open. Copied.
void fc_export_presets(const FcExportPreset *presets, size_t count);
// Draws the options of the export dialog, without changing what is remembered.
bool fc_headless_export(const char *png_path, const char *preset);
// The Settings window (src/platform/settings.m). Choices in it are kept with
// fc_set_setting, or go to the app through fc_app_menu.
void fc_show_settings(void);
// Whether it has the keyboard, or a sheet of its own does.
bool fc_settings_have_keys(void);
// One of its tabs, by name ("General" if none matches), without showing it.
bool fc_headless_settings(const char *png_path, const char *tab);
void fc_show_settings_page(const char *title);

// The models for AI, by their place in weights.m; see model.m. Main thread.
typedef struct {
    bool there, loading;
    float share;       // of the download
    char problem[256]; // what went wrong with the last one, or ""
} FcModelState;
FcModelState fc_model_state(int model);
void fc_model_download(int model);
void fc_model_stop(int model);
void fc_model_remove(int model);

// Assistants (src/platform/assistant.m, src/mcp/live.zig). They come in over a
// socket in a folder of the user's own. All return -1 if that fails.
int fc_assistant_listen(void);        // also if another copy of the app has it
void fc_assistant_unlisten(int socket);
int fc_assistant_accept(int socket);  // only programs of the same user
int fc_assistant_connect(void);
void fc_open_app(void);               // this one, with a window
// Between these, what the app has to tell is printed for the assistant.
void fc_assistant_working(bool on);
// Between these, menus and choices are printed instead of shown.
void fc_assistant_acts(bool on);
bool fc_assistant_is_working(void);
bool fc_assistant_is_acting(void);
// What the user is doing in the window.
enum { FC_USER_FREE, FC_USER_TYPES, FC_USER_FILLS_IN, FC_USER_DRAGS, FC_USER_ASKED };
int fc_user_busy(void);
// Whether the window is in front and has nothing open that waits for an answer. Always
// true without a window.
bool fc_window_listens(void);

// Pages of a PDF, in points from the top left.
typedef struct {
    float rect[4];             // x0 y0 x1 y1
    const uint16_t *pixels;    // 16-bit grey (1 channel) or RGB (3), display-encoded
    uint32_t width, height;
    int channels;
    float keyline;             // a black line this wide around it, in points; 0 for none
} FcPdfImage;
typedef struct {
    float x, y;                // the baseline, at the left, middle or right end of the text
    float size;
    int alignment;             // 0 left, 1 centre, 2 right
    float grey;                // 0 is black
    float width;               // shortened in the middle to fit, if not 0
    const char *text;          // UTF-8
} FcPdfText;
typedef struct {
    const FcPdfImage *images;
    size_t image_count;
    const FcPdfText *texts;
    size_t text_count;
} FcPdfPage;
// Writes pages of `width` by `height` points. Grey pixels are in the colors of
// `grey_icc`, RGB ones in those of `rgb_icc`. Any thread. False if it fails.
bool fc_write_pdf(const char *path, float width, float height, const FcPdfPage *pages, size_t count,
                  const uint8_t *grey_icc, size_t grey_len, const uint8_t *rgb_icc, size_t rgb_len, const char *title);
// Shows the print dialog for a PDF, on paper of that size. Without a window it
// only says what it would print.
void fc_print_pdf(const char *path, const char *title, float width, float height);
// Asks where to save a file; leads to fc_app_menu(command, path).
void fc_choose_save(int command, const char *message, const char *name, const char *start);

// Asks where and how to export, then for a folder if the options say so; leads
// to fc_app_export. `directory` is where that question begins.
void fc_show_export_dialog(const char *directory, const char *message);
// Asks what to do about a file that is there already; leads to fc_app_existing.
// `batch` if several pictures are exported, `more` if some come after this one.
// Without a window the export is stopped.
void fc_ask_existing(const char *path, bool batch, bool more);
// Draws that question, with an example.
bool fc_headless_ask_existing(const char *png_path, bool batch);
// Asks before doing something; leads to fc_app_command(FC_CMD_CONFIRMED) if the
// answer is yes. Without a window the answer is yes.
// Whether there is anybody to ask: a window, or a client without one.
bool fc_can_ask(void);
void fc_confirm(const char *title, const char *message, const char *action);
// Tells something that needs more room than the status bar. Without a window
// it is printed.
void fc_inform(const char *title, const char *message);
// Asks to choose between two answers; leads to fc_app_menu(command, value)
// with the value of the one chosen. Without a window, the first is chosen.
// The second and its value may be null, for a question to answer with yes or Cancel.
void fc_choose(const char *title, const char *message, int command, const char *first, const char *first_value, const char *second, const char *second_value);
// What importing pictures asks, leading to fc_app_menu(command, value) as well. Each tick
// adds something to the value. Without a window the boxes stay as they are at first.
typedef struct {
    const char *message; // comes after that of the question
    uint64_t bytes[2];   // how much to download for each answer, drawn as a part of the disk
} FcImportNumbers;
typedef struct {
    const char *message;
    const char *answers[2]; // the second may be null
    // The boxes, which are ticked at first, and what each adds. The second is in a group of
    // its own with a heading, and may be null.
    const char *parts[2], *parts_added[2];
    const char *group;
    FcImportNumbers numbers[4];    // 1 more with the first, and 2 more with the second
    // The same for downloading, which isn't at first, and can't be if there is nothing to download.
    const char *download, *download_added;
    uint64_t total, free; // of the disk, in bytes
    uint64_t reserve;     // what downloading leaves free
    const char *names[2]; // of the answers, beside the disk
} FcImportQuestion;
void fc_choose_import(const char *title, int command, const char *first_value, const char *second_value, const FcImportQuestion *question);
// Moves a file to the Trash. If that fails, `why` (may be null) says so in
// words, and the file is still there.
bool fc_trash(const char *path, char *why, size_t size);
// Selects files in the Finder. Without a window neither this nor fc_copy_text
// does anything but print what it was given.
void fc_show_in_finder(const char *const *paths, size_t count);
void fc_copy_text(const char *text);
// Calls fc_app_save after a pause, restarting the wait if already pending.
void fc_save_soon(void);
void fc_set_title(const char *title, const char *path);
enum { FC_CURSOR_ARROW, FC_CURSOR_CROSSHAIR, FC_CURSOR_HAND, FC_CURSOR_GRAB, FC_CURSOR_EW, FC_CURSOR_NS, FC_CURSOR_NWSE, FC_CURSOR_NESW, FC_CURSOR_ROTATE };
void fc_set_cursor(int cursor);

// Rasterises `count` codepoints for every font into the atlas; out[font * count + i].
void fc_load_fonts(float scale, const uint32_t *codepoints, size_t count, FcGlyph *out);

enum { FC_FORMAT_TIFF, FC_FORMAT_JXL, FC_FORMAT_JPEG };
// Encodes 16-bit grey (1 channel) or RGB (3) as TIFF (16-bit) or JPEG (8-bit) with the given ICC
// profile. Any thread. Returns a malloc'd buffer, or null. With `owner` it is the encoder's own
// instead of a copy, as it is large, until `fc_encoded_free` of what is put there.
uint8_t *fc_encode_image(const uint16_t *pixels, uint32_t width, uint32_t height, int channels, int format, float quality,
                         const uint8_t *icc, size_t icc_len, size_t *out_len, void **owner);
void fc_encoded_free(void *owner);

// Lets the window show colors that sRGB doesn't have, which are below 0 or above 1
// there. macOS converts them for the screen, and cuts off what that doesn't have.
void fc_show_wide_color(bool on);
// Lets the window show more than white, on screens that can.
void fc_show_hdr(bool on);
// How many times as bright as white what is being drawn can get: just now, as it
// depends on the brightness of the screen, and at best. 1 if it can't, and for
// anything but the window.
float fc_hdr_room(float *best);

bool fc_upload_image(const void *half_floats, uint32_t width, uint32_t height);
// The same for a picture in color, until the next `fc_upload_image`: the scan in
// the colors of the camera, with white balance. Of FcImageView, only the frame,
// what Detail and Presence do, the vignette, the room for HDR and how much to dim the shadows, the bands of the test strip, and which mask to show in red and
// where masks are, and marks for pure black and white, apply to it.
bool fc_upload_colors(const void *red, const void *green, const void *blue, uint32_t width, uint32_t height);
// How to finish it. `tables` are color.Curves in src/pipeline/color/color.zig: that of the picture,
// then of each mask, and all of these for each band of the test strip. If it has HDR,
// as many for that follow. `count` floats. `video` and `hdr` are
// the same for a video monitor.
void fc_upload_color_finish(const FcColorFinish *finish, const FcColorFinish *video, const FcColorFinish *hdr, const float *tables, size_t count);
// The table of a process, as Table.forShader in src/resources/camera_profile/camera_profile.zig writes it, or
// Table.none. Must come before the first picture in color.
void fc_upload_color_look(const float *values, size_t count);
// The table of a film look, as Stock.forShader in src/pipeline/color/film_look/stocks.zig writes it, or Stock.none.
// As the other, it must come before the first picture in color.
void fc_upload_film_stock(const float *values, size_t count);
// For tests: what the shader makes of `n` colors of the camera, four floats
// each. The fourth is how much there is of every other mask, the first included;
// of the rest there is what is left. With `detail` in `view`, that is applied as well,
// with layers made up from the fourth, and with `proof` the paper, whose fourth value comes out too. Without it the fourth is the
// brightest channel in `measured`. 0 if it worked, 1 without a GPU, 2 if the shader failed.
int fc_test_colors(const char *shaders, const FcImageView *view, const FcColorFinish *finish, const float *tables, size_t count, const float *look, size_t look_count, const float *stock, size_t stock_count, const float *papers, size_t paper_count, const float *in, float *out, size_t n);
// Send part of the picture again. `pixels` is all of it.
void fc_update_image(const void *pixels, uint32_t x, uint32_t y, uint32_t w, uint32_t h);
// The same after `fc_upload_colors`.
void fc_update_colors(const void *red, const void *green, const void *blue, uint32_t x, uint32_t y, uint32_t w, uint32_t h);
// Tables of the same size one after the other: the picture, then each mask. For
// a test strip of paper grades, these for each band.
void fc_upload_curve(const float *values, size_t count);
// The same for the picture before editing. Null pixels free the memory.
bool fc_upload_before(const void *half_floats, uint32_t width, uint32_t height);
void fc_upload_before_curve(const float *values, size_t count);
// The same in color: how to finish it, as for `fc_upload_color_finish`, with the
// table of its process, and the scan without repairs, if the picture has any. Null
// frees the memory. Without the first there is no split, except beside a print.
void fc_upload_before_finish(const FcColorFinish *finish, const FcColorFinish *video, const FcColorFinish *hdr, const float *tables, size_t count, const float *look, size_t look_count);
bool fc_upload_before_colors(const void *red, const void *green, const void *blue, uint32_t width, uint32_t height);
// What toning adds to each tone: red, green, blue and nothing. `count` floats.
void fc_upload_toning(const float *values, size_t count);
// The same to show the picture as in print, toning included.
void fc_upload_proof(const float *values, size_t count);
// What paper makes of colors: InColors.grids in src/output/print/proof.zig.
void fc_upload_color_proof(const float *values, size_t count);
// What local contrast (four 16-bit floats per sample), sharpening and blur
// (one per pixel) are made of, mottle, and log2 of the light without grain.
// Null frees the memory. A picture in color has the first three as well, of which
// SOFT is for red, and the last two.
enum { FC_LAYER_BANDS, FC_LAYER_FINE, FC_LAYER_SOFT, FC_LAYER_MOTTLE, FC_LAYER_GUIDE, FC_LAYER_SOFT_GREEN, FC_LAYER_SOFT_BLUE, FC_LAYER_CALM, FC_LAYER_GLOW, FC_LAYER_GLOW_ABOVE, FC_LAYERS };
void fc_upload_layer(int layer, const void *half_floats, uint32_t width, uint32_t height);
// How to make FINE or one of the SOFT layers: what detail.recipe in src/pipeline/detail/detail.zig
// says.
typedef struct {
    float weights[4]; // how much each channel counts, in monochrome only the first, and 1 for a pixel less its surroundings, or -1 for the other way round
    float full;       // the most light that counts in a channel
    float reach;      // of the kernel, to each side, or 0 for a wide blur
    float box;        // of a wide blur: how far the average reaches to each side, in the picture at a quarter of the size
    float pad;
    float bell[40];   // the kernel
} FcLayerRecipe;
// How many threads share the pixels that a narrow blur reads: along it, and to its side.
enum { FC_GROUP_ALONG = 64, FC_GROUP_ASIDE = 8 };
// Make it on the GPU, from what `fc_upload_image` or `fc_upload_colors` sent. What is drawn from now on has
// it. False if there is no memory for it.
bool fc_make_layer(int layer, const FcLayerRecipe *recipe);
// For tests: the same of three planes, into `out`. 0 if it worked, 1 without a GPU, 2 if it failed.
int fc_test_layer(const char *shaders, const FcLayerRecipe *recipe, const void *const planes[3], uint32_t width, uint32_t height, void *out);
// How much mask `index` covers, all of one size. After a change of size, all
// have to be uploaded again.
void fc_upload_mask(uint32_t index, const uint16_t *values, uint32_t width, uint32_t height);
// Thumbnails share one texture, divided into square slots. `pixels` are 8-bit
// grey, packed, at most FC_THUMB_SIZE either way. `palette` has the color of
// each of the 256 tones, as RGBA. `tints` is null for those, or how much more red
// and blue there is, 128 for none, in pairs, FC_TINT_SIZE either way for the slot.
enum { FC_THUMB_SIZE = 512, FC_THUMB_ACROSS = 16, FC_THUMB_SLOTS = 256, FC_TINT_SIZE = 128 };
void fc_upload_thumbnail(uint32_t slot, const uint8_t *pixels, uint32_t width, uint32_t height, const uint8_t *palette, const uint8_t *tints);

// The preview stored in a RAW as linear grey, at most `max` pixels either way,
// and the clockwise quarter turns that make it upright. Any thread.
bool fc_load_preview(const char *path, float *pixels, uint32_t max, uint32_t *width, uint32_t *height, int *turns);
// False if there is no such file. `offline` (may be null): reading it would
// download it first. Any thread.
bool fc_file_info(const char *path, int64_t *modified_ns, uint64_t *size, bool *offline);
// Bytes that the disk a file is on has, and that are left. Both are 0 if that can't be
// told. Any thread.
void fc_disk_space(const char *path, uint64_t *total, uint64_t *left);
// Whether both are there and are the same file, however they are spelled. Any thread.
bool fc_same_file(const char *a, const char *b);
// Follow the download of a file by whatever keeps it in the cloud, until called
// for another one or null. Main thread, as is the next.
void fc_follow_download(const char *path);
// The part that is there, or -1 if it isn't being told.
float fc_download_share(void);
// A file name as it should be shown, with accented letters composed. Any thread.
void fc_display_name(const char *name, char *out, size_t size);
// Calls fc_app_folder_changed when something is added or removed, until the
// next call. Also when the app comes to the front.
void fc_watch_folder(const char *path);
// The app's own folder for files that can be made again, or "".
void fc_cache_folder(char *out, size_t size);
// A folder of the app for the user's own files, such as "Presets", or "". It may
// not be there yet.
void fc_support_folder(const char *name, char *out, size_t size);
// One that came with the app, in its Resources.
void fc_resource_folder(const char *name, char *out, size_t size);

void fc_upload_waveform(const uint8_t *values, uint32_t width, uint32_t height);
// One of FC_SCOPE_, in RGBA on black.
void fc_upload_scope(int which, const uint32_t *pixels, uint32_t width, uint32_t height);

// ---- application entry points, implemented in Zig --------------------------

enum { FC_EVENT_MOVE, FC_EVENT_DOWN, FC_EVENT_UP, FC_EVENT_SCROLL, FC_EVENT_MAGNIFY, FC_EVENT_KEY, FC_EVENT_KEY_UP, FC_EVENT_LEAVE,
       FC_EVENT_MENU }; // a click for the context menu
enum { FC_MOD_SHIFT = 1, FC_MOD_CMD = 2, FC_MOD_ALT = 4 };
enum { FC_KEY_ENTER = 13, FC_KEY_ESCAPE = 27, FC_KEY_SPACE = 32, FC_KEY_DELETE = 127,
       FC_KEY_UP = 0xF700, FC_KEY_DOWN, FC_KEY_LEFT, FC_KEY_RIGHT };

typedef struct {
    int type;
    float x, y;       // pointer, points, origin top left
    float dx, dy;     // scroll, points
    float magnify;    // pinch, relative change
    int clicks;
    uint32_t key;     // lower-case character
    uint32_t mods;
    bool second;      // in the window on another screen
    bool pen;         // of a tablet, which tells the pressure
    bool eraser;      // its other end, or a button set to that
    float pressure;   // 0 to 1
    double at;        // when it happened, in seconds since some moment, or 0 for now
} FcEvent;

enum {
    FC_CMD_UNDO, FC_CMD_REDO, FC_CMD_FIT, FC_CMD_ACTUAL, FC_CMD_ZOOM_IN, FC_CMD_ZOOM_OUT,
    FC_CMD_CROP, FC_CMD_INVERT, FC_CMD_FLIP_H, FC_CMD_FLIP_V, FC_CMD_ROTATE_CW, FC_CMD_ROTATE_CCW,
    FC_CMD_AUTO, FC_CMD_RESET_GRADE, FC_CMD_EXPORT,
    FC_CMD_LENS_AUTO, FC_CMD_LENS_PROFILE, FC_CMD_LENS_RELOAD,
    FC_CMD_PATHS,       // the page of the Settings window with the folders for profiles
    FC_CMD_RESET_PANELS, FC_CMD_BROWSER, FC_CMD_FOLDER, FC_CMD_NEXT, FC_CMD_PREVIOUS,
    FC_CMD_FULLSCREEN, FC_CMD_GRID, FC_CMD_LOUPE, FC_CMD_EDIT, FC_CMD_SELECT_ALL,
    FC_CMD_RATE_0, FC_CMD_RATE_1, FC_CMD_RATE_2, FC_CMD_RATE_3, FC_CMD_RATE_4, FC_CMD_RATE_5,
    FC_CMD_TRASH, FC_CMD_TRASH_EDITS,
    FC_CMD_REJECT,     // or keep again, if all of them are rejected
    FC_CMD_TRASH_REJECTED,
    FC_CMD_CONFIRMED,  // the answer to fc_confirm
    FC_CMD_MASK_LINEAR, FC_CMD_MASK_RADIAL, FC_CMD_MASK_BRUSH, FC_CMD_MASK_OVERLAY,
    FC_CMD_HEAL, FC_CMD_COPY, FC_CMD_PASTE,
    // The value of these is the name of a preset, empty for the default one.
    FC_CMD_PRESET_APPLY, FC_CMD_PRESET_VERSION, FC_CMD_PRESET_SAVE, FC_CMD_PRESET_DELETE,
    FC_CMD_DEFAULT_SAVE, FC_CMD_DEFAULT_RESET,
    FC_CMD_VERSION_NEW, FC_CMD_VERSION_USE, FC_CMD_VERSION_DELETE,
    FC_CMD_SPLIT,
    FC_CMD_INFO, FC_CMD_INFO_RAW,
    FC_CMD_ORIGINAL_PROFILE, FC_CMD_ORIGINAL_FORMAT,
    FC_CMD_FLAT_FILE,
    FC_CMD_FLAT_OWN, // the light that the DNG itself has
    FC_CMD_INFO_LENS,
    FC_CMD_KEYS,
    FC_CMD_COPY_PICTURE,
    FC_CMD_OPEN, FC_CMD_SHOW_IN_FINDER, FC_CMD_COPY_NAME,  // for what was right-clicked in the browser
    FC_CMD_PROOF,
    FC_CMD_PAPER,       // the value is a kind of paper, or the path of a profile
    FC_CMD_PAPER_FILE,
    FC_CMD_PAPER_VERSION,
    FC_CMD_CLIPPING, FC_CMD_ZONES,
    FC_CMD_HDR,         // highlights brighter than white, on or off
    FC_CMD_ROLL,        // measure what is selected as one roll, asking first if need be
    FC_CMD_ROLL_SHARE,  // the value is what the frames share: "both" or "base"
    FC_CMD_STITCH,      // make one picture of what is selected, asking first
    FC_CMD_STACK,       // make one picture that is sharp throughout of what is selected
    FC_CMD_STITCH_KEEP, // the value is how much of it to keep: "rectangle" or "everything"
    FC_CMD_DEVELOPMENT, // judge how what is selected was exposed and developed
    FC_CMD_BEND,        // find the distortion of the taking lens from what is selected
    FC_CMD_PRINT_PAGE,
    FC_CMD_PRINT,       // the contact sheet, from the Print page
    FC_CMD_SAVE_PDF,    // asks where; the value of the answer is the path
    FC_CMD_SHEET_PAPER, // the value is a kind of paper, by its name in src/output/print/sheet.zig
    FC_CMD_SEARCH,         // type what to search for in the library
    FC_CMD_LIBRARY_ADD,    // the value is a folder, or empty to ask for one
    FC_CMD_LIBRARY_REMOVE, // the value is one of its folders
    FC_CMD_PROCESS,        // the value is "embedded", "film", or the name of an imported file
    FC_CMD_MODEL,       // download an AI model; the value is its id, or empty for none
    FC_CMD_PROCESS_FILE,   // import one; the value is its path, or empty to ask for one
    FC_CMD_PROCESS_FOLDER, // show the imported ones in the Finder
    FC_CMD_SMART_LOOK,     // add one; the value is its name in src/pipeline/smart_looks/looks.zig
    FC_CMD_LENS_OWN,       // show the app's folder for lens profiles in the Finder
    FC_CMD_INSPECT,        // show what is written in the original file
    FC_CMD_PROCESS_NEW,    // make one, in a dialog
    FC_CMD_PROCESS_MATRIX, // in that dialog: the value is one of Process.Colors in src/resources/camera_profile/process.zig, or the name of a file
    FC_CMD_PROCESS_MATRIX_FILE, // the same, but import the file first; empty to ask for one
    FC_CMD_LIGHTROOM,        // import from a catalog of Lightroom; the value is its path, or empty to ask for one
    FC_CMD_CAPTURE_ONE,      // the same from one of Capture One
    FC_CMD_CATALOG_IMPORT,   // the answer to what: "folder" or "all", then ",look", ",negative_lab" and ",download" if ticked
};

// A text field over the interface, for as long as it is asked for: the first
// call opens it with `text` selected, the next ones move it. However it ends,
// fc_app_text is told, with NULL if the user gave up. `entered`: with Return.
void fc_edit_text(const char *text, float x, float y, float w, float h);
void fc_end_text(void);

void fc_app_text(const char *text, bool entered);
void fc_app_event(const FcEvent *event);
// `second` for the window with the picture on another screen, in case there is one.
void fc_app_render(bool second, float width, float height, float scale);
// Whether that window has the keyboard, so that commands are about it.
void fc_app_second_has_keys(bool has);
// How to draw the picture in the middle of a frame of video that big. False if
// none is open. Right after fc_app_render; `fc_hdr_room` is that of the monitor.
bool fc_app_video(uint32_t width, uint32_t height, FcImageView *image, bool *own_before);
void fc_app_open(const char *path);
void fc_app_command(int command);
bool fc_app_command_enabled(int command);
void fc_app_wake(void);
void fc_app_menu(int command, const char *value);
void fc_app_left_fullscreen(void); // by any means
void fc_app_folder_changed(void);  // the watched folder
// `folder` is the one asked for after the options, or empty.
void fc_app_export(const char *folder, const FcExportOptions *options);
// What to do about the file asked about, an FC_EXISTING_ other than ASK, or -1
// to stop. `all` if it goes for the rest of the export.
void fc_app_existing(int existing, bool all);
// Where the first picture would go, or what is wrong with the options. False if
// something is.
bool fc_app_export_example(const FcExportOptions *options, char *out, size_t size);
// What a file name can be made from, for the i-th: `{name}`, and what it is.
// False past the last.
bool fc_app_export_token(size_t i, const char **name, const char **what);
// Saves a preset, or deletes it if `options` is null. One of the same name is only
// replaced if `replace`. Leads to fc_export_presets.
// Returns null, or what is wrong.
const char *fc_app_export_preset(const char *name, const FcExportOptions *options, bool replace);
bool fc_app_field(size_t field, const char *value); // false if it makes no sense
void fc_app_field_back(size_t field);  // keep it as it was after all; shows the fields again
void fc_app_fields_done(bool ok);
void fc_app_save(void);
void fc_app_quit(void);  // last call: save and finish any export
const char *fc_app_model_path(int model); // where it is kept, or "". Any thread
void fc_app_model_changed(void);         // it came or went
void fc_app_preferences_changed(void);  // something in the Settings window
void fc_app_colors_chosen(void);         // something the scopes may go by: in the export window, or for the video monitor
bool fc_monitor_hdr(void);               // the video monitor gets HDR, or would if it were there

// Where the app looks for files, in that order (src/app/paths.zig), for the Settings window.
enum { FC_PATHS_LENS, FC_PATHS_CAMERA, FC_PATHS_KINDS };
enum { FC_PATH_OWN, FC_PATH_EXTRA, FC_PATH_ADOBE };
typedef struct {
    char path[1024];
    int whose;          // one of FC_PATH_; only extra ones can be removed
    bool there;
} FcPath;
size_t fc_app_paths(int kind, FcPath *out, size_t most);  // returns how many
bool fc_app_add_path(int kind, const char *path);         // false if it is there already
void fc_app_remove_path(int kind, const char *path);

// The DaVinci Resolve Micro Color Panel (src/app/color_panel/color_panel.zig), for the Settings
// window.
typedef struct {
    bool on;            // switched on in the settings, connected or not
    int light;          // of the keys, in percent
    int least, most;    // that can be chosen
    bool reverse;       // masks move against the trackballs
    char state[256];    // in words
    int battery;        // percent, or -1 if not known
    bool charging;
} FcColorPanel;
FcColorPanel fc_app_color_panel(void);
void fc_app_color_panel_look(void);     // from now on, tell of panels that come and go
void fc_app_color_panel_use(void);      // the settings changed, or a panel may be free again
void fc_color_panel_changed(void);      // from any thread: what fc_app_color_panel says is different
