/* Signal: place Waybar's GTK tooltips at the bottom center of the output,
 * above normal windows, instead of next to the hovered module.
 *
 * Loaded only into waybar.service via LD_PRELOAD. Intercepts GTK3's
 * gdk_window_move_to_rect() for GtkTooltipWindow popups and anchors them to
 * the monitor's bottom-center point using a small bottom margin.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <gtk/gtk.h>
#include <glib.h>

typedef void (*move_to_rect_fn)(GdkWindow *, const GdkRectangle *, GdkGravity,
                                GdkGravity, GdkAnchorHints, gint, gint);

/* Keep the GTK3 shim from leaking into processes Waybar launches: child GTK4
 * apps abort with "GTK 2/3 symbols detected" if libgtk-3 is preloaded. */
__attribute__((constructor))
static void signal_strip_preload_for_children(void) {
  const char *preload = getenv("LD_PRELOAD");
  if (preload && strstr(preload, "waybar-center-tooltip.so")) {
    unsetenv("LD_PRELOAD");
  }
}

static int tooltip_margin(void) {
  const char *env = getenv("SIGNAL_TOOLTIP_MARGIN");
  if (env && *env) {
    char *end = NULL;
    long v = strtol(env, &end, 10);
    if (end != env && v >= 0 && v <= 500) return (int)v;
  }
  return 36;
}

static gint64 tooltip_delay_us(void) {
  const char *env = getenv("SIGNAL_TOOLTIP_DELAY_MS");
  if (env && *env) {
    char *end = NULL;
    long v = strtol(env, &end, 10);
    if (end != env && v >= 0 && v <= 60000) return (gint64)v * 1000;
  }
  return 3000 * 1000;
}

/* GTK 3.10+ ignores GtkSettings:gtk-tooltip-timeout and hardcodes the 500ms
 * hover / 60ms browse delays in gtktooltip.c. GTK names those timeout sources
 * right after creating them, so push tooltip timers out to Signal's delay by
 * overriding the source ready time once the name is known. Hide/cancel paths
 * remove the same source, so pointer-leave still cancels cleanly. */
void g_source_set_name_by_id(guint tag, const char *name) {
  static void (*real)(guint, const char *) = NULL;
  if (!real) real = (void (*)(guint, const char *))dlsym(RTLD_NEXT, "g_source_set_name_by_id");
  if (real) real(tag, name);

  if (!name) return;
  if (strcmp(name, "[gtk+] tooltip_popup_timeout") != 0) return;

  GSource *source = g_main_context_find_source_by_id(NULL, tag);
  if (source) {
    g_source_set_ready_time(source, g_get_monotonic_time() + tooltip_delay_us());
  }
}

void gdk_window_move_to_rect(GdkWindow *window, const GdkRectangle *rect,
                             GdkGravity rect_anchor, GdkGravity window_anchor,
                             GdkAnchorHints hints, gint dx, gint dy) {
  static move_to_rect_fn real = NULL;
  if (!real) real = (move_to_rect_fn)dlsym(RTLD_NEXT, "gdk_window_move_to_rect");

  gpointer user = NULL;
  gdk_window_get_user_data(window, &user);
  const char *type = user ? G_OBJECT_TYPE_NAME(user) : NULL;
  if (type && strstr(type, "Tooltip")) {
    GdkDisplay *display = gdk_window_get_display(window);
    GdkWindow *parent_window = NULL;
    if (user && GTK_IS_WINDOW(user)) {
      GtkWindow *parent = gtk_window_get_transient_for(GTK_WINDOW(user));
      if (parent) parent_window = gtk_widget_get_window(GTK_WIDGET(parent));
    }

    GdkMonitor *monitor = NULL;
    if (parent_window) {
      monitor = gdk_display_get_monitor_at_window(display, parent_window);
    }
    if (!monitor && display) monitor = gdk_display_get_primary_monitor(display);

    int sw = 0, sh = 0;
    if (monitor) {
      GdkRectangle geom;
      gdk_monitor_get_geometry(monitor, &geom);
      sw = geom.width;
      sh = geom.height;
    } else {
      GdkScreen *screen = gdk_window_get_screen(window);
      sw = gdk_screen_get_width(screen);
      sh = gdk_screen_get_height(screen);
    }

    // The anchor rect is in the transient parent surface's local coordinate
    // space (Waybar spans the top of its monitor), so use monitor dimensions
    // directly instead of global monitor origin minus parent origin: on a
    // Wayland layer surface get_origin(parent) can be (0,0) even when the
    // monitor is offset, which pushed the tooltip to the screen edge.
    int margin = tooltip_margin();
    GdkRectangle bottom = {
        sw / 2,
        sh - margin,
        1,
        1,
    };
    real(window, &bottom, GDK_GRAVITY_NORTH, GDK_GRAVITY_SOUTH,
         GDK_ANCHOR_SLIDE_X | GDK_ANCHOR_SLIDE_Y, 0, 0);
    return;
  }

  real(window, rect, rect_anchor, window_anchor, hints, dx, dy);
}
