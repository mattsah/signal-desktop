/* Signal: keep GNOME Showtime at the size Niri assigned instead of letting
 * its "fit window to video" animation fight the tiling compositor.
 *
 * Loaded only into Showtime via its launcher using LD_PRELOAD. Intercepts
 * g_object_set_property() and ignores changes to a GtkWindow's
 * default-width/default-height properties, including Showtime's initial
 * fit-to-video resize when a video is opened at launch.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <glib-object.h>

typedef void (*set_property_fn)(GObject *, const gchar *, const GValue *);
typedef GType (*get_type_fn)(void);

/* Do not leak GTK4 preloading into helper processes Showtime launches. */
__attribute__((constructor))
static void strip_preload_for_children(void) {
  const char *preload = getenv("LD_PRELOAD");
  if (preload && strstr(preload, "showtime-no-resize.so")) {
    unsetenv("LD_PRELOAD");
  }
}

static gboolean is_gtk_window(GObject *object) {
  static get_type_fn window_get_type = NULL;
  if (!window_get_type) {
    window_get_type = (get_type_fn)dlsym(RTLD_DEFAULT, "gtk_window_get_type");
  }
  return window_get_type &&
    G_TYPE_CHECK_INSTANCE_TYPE(object, window_get_type());
}

/* Showtime's window template defaults are 800x500; allow only those (or a
 * reset) as initial defaults, and block every fit-to-video resize before and
 * after mapping. */
static gboolean allow_default_size(const GValue *value) {
  if (!value || !G_VALUE_HOLDS_INT(value)) return FALSE;
  int v = g_value_get_int(value);
  return v <= 0 || v == 800 || v == 500;
}

void g_object_set_property(GObject *object, const gchar *property_name,
                           const GValue *value) {
  static set_property_fn real = NULL;
  if (!real) real = (set_property_fn)dlsym(RTLD_NEXT, "g_object_set_property");
  if (object && property_name &&
      (strcmp(property_name, "default-width") == 0 ||
       strcmp(property_name, "default-height") == 0) &&
      is_gtk_window(object) && !allow_default_size(value)) {
    return;
  }
  if (real) real(object, property_name, value);
}
